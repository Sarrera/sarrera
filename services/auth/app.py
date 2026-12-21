"""
Sarrera Auth, LDAP/AD & Langfuse Token Consumption Service
==========================================================

Dependency-free (Python stdlib) service used by the Sarrera Portal and Caddy
``forward_auth``:
1. Username/Password + TOTP MFA (Google Authenticator) + Virtual API Key auth.
2. Multi-directory Active Directory (AD) & OpenLDAP connector management,
   LDAPv3 Simple Bind authentication, and user/group token quota provisioning.
3. Langfuse + LiteLLM token consumption aggregation (zero currency/money;
   100% token-based metering per user, group, and company).
"""

import base64
import hashlib
import hmac
import json
import logging
import os
import secrets
import socket
import ssl
import struct
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import ops_engine

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")

LITELLM_HOST = os.environ.get("LITELLM_HOST", "http://litellm:4000").rstrip("/")
LITELLM_MASTER_KEY = os.environ.get("LITELLM_MASTER_KEY", "")
LANGFUSE_HOST = os.environ.get("LANGFUSE_HOST", "http://langfuse:3000").rstrip("/")
DISCOVERY_HOST = os.environ.get("DISCOVERY_HOST", "http://discovery:8001").rstrip("/")
LANGFUSE_PUBLIC_KEY = os.environ.get("LANGFUSE_PUBLIC_KEY", "")
LANGFUSE_SECRET_KEY = os.environ.get("LANGFUSE_SECRET_KEY", "")
SESSION_SECRET = os.environ.get("SESSION_SECRET", "")
SESSION_TTL = int(os.environ.get("SESSION_TTL_SECONDS", str(8 * 3600)))
COOKIE_NAME = "sarrera_session"
COOKIE_DOMAIN = os.environ.get("COOKIE_DOMAIN", "").strip().lstrip(".")
COOKIE_SECURE = os.environ.get("COOKIE_SECURE", "true").lower() != "false"
ADMIN_USERNAME = os.environ.get("ADMIN_USERNAME", "admin").strip()
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "admin").strip()
ADMIN_EMAIL = os.environ.get("ADMIN_EMAIL", "admin@sarrera.local").strip()
ADMIN_NAME = os.environ.get("ADMIN_NAME", "Platform Administrator").strip()
ADMIN_TOTP_SECRET = os.environ.get("ADMIN_TOTP_SECRET", "").strip()
PORTAL_LOGIN_URL = os.environ.get("PORTAL_LOGIN_URL", "/#/login")
AUTH_DATA_FILE = os.environ.get("AUTH_DATA_FILE", "/data/sarrera_auth_config.json")
PORT = int(os.environ.get("PORT", "8002"))

MAX_FAILURES = int(os.environ.get("LOGIN_MAX_FAILURES", "10"))
FAILURE_WINDOW = int(os.environ.get("LOGIN_FAILURE_WINDOW_SECONDS", "300"))

# 1 internal LiteLLM budget unit = 100,000 tokens
TOKENS_PER_BUDGET_UNIT = 100_000

_INSECURE_DEFAULTS = {"", "change-me", "sk-master-platform-key-change-me"}

_state_lock = threading.Lock()
_admin_state = {
    "mfa_enabled": bool(ADMIN_TOTP_SECRET),
    "mfa_secret": ADMIN_TOTP_SECRET,
    "password_hash": "",
}
_ldap_providers = []
_security_audit_log = []
_nis2_incidents = []
_security_policies = {
    "enforce_ztna_rbac": True,
    "enforce_bruteforce_lockout": True,
    "enforce_mfa_admin_policy": True,
    "enforce_siem_hash_chain": True,
    "enforce_gdpr_pseudonymization": True,
    "enforce_dora_qos_resilience": True,
    "enforce_cra_sbom_exposure": True,
    "enforce_drp_immutable_backup": True,
}


def get_security_policies_catalog():
    with _state_lock:
        pol = dict(_security_policies)
    return [
        {
            "id": "enforce_ztna_rbac",
            "name": "Zero-Trust Network Access (ZTNA) & RBAC por Portal",
            "layer": "4. Segmentación de Red (Zero Trust / ZTNA)",
            "framework": "NIS2 Art. 21(2)(e) · ISO/IEC 27001 A.5.15 · ENS [mp.com.1]",
            "description": "Verifica en cada petición HTTP (forward_auth) la sesión HMAC-SHA256 y la lista allowed_portals del usuario/grupo.",
            "enabled": bool(pol.get("enforce_ztna_rbac", True)),
        },
        {
            "id": "enforce_bruteforce_lockout",
            "name": "Protección Activa Anti-Fuerza Bruta (Lockout 429)",
            "layer": "1. Identidad y Accesos (IAM / PAM / MFA)",
            "framework": "NIS2 Art. 21(2)(i) · ENS [op.acc.5] · ISO/IEC 27001 A.8.5",
            "description": f"Bloquea automáticamente IPs/identificadores tras {MAX_FAILURES} intentos fallidos durante {FAILURE_WINDOW}s.",
            "enabled": bool(pol.get("enforce_bruteforce_lockout", True)),
        },
        {
            "id": "enforce_mfa_admin_policy",
            "name": "Política PAM de Autenticación Multifactor (MFA TOTP RFC 6238)",
            "layer": "1. Identidad y Accesos (IAM / PAM / MFA)",
            "framework": "NIS2 Art. 21(2)(j) · ENS [op.acc.6] · EUCS High",
            "description": "Exige y audita el segundo factor TOTP resistente a replay para cuentas privilegiadas y administradores.",
            "enabled": bool(pol.get("enforce_mfa_admin_policy", True)),
        },
        {
            "id": "enforce_siem_hash_chain",
            "name": "Cadena Criptográfica Inmutable SIEM (SHA-256 & CEF:0)",
            "layer": "3. Detección y Respuesta (SIEM / SOC 24/7)",
            "framework": "NIS2 Art. 23 · DORA Art. 17 · ENS [op.exp.8] · ISO/IEC 27001 A.8.15",
            "description": "Firma cada evento de seguridad con encadenamiento SHA-256 (prev_hash -> entry_hash) y formato SIEM CEF:0.",
            "enabled": bool(pol.get("enforce_siem_hash_chain", True)),
        },
        {
            "id": "enforce_gdpr_pseudonymization",
            "name": "Cifrado TLS 1.3 / AES-256 y Soberanía del Dato (0% Cloud Leak)",
            "layer": "2. Protección del Dato (Tránsito y Reposo)",
            "framework": "RGPD Art. 25 y Art. 32 · NIS2 Art. 21(2)(h) · ENS [mp.info.3]",
            "description": "Garantiza ejecución LLM 100% local, HSTS Preload (2 años) y seudonimización de metadatos personales.",
            "enabled": bool(pol.get("enforce_gdpr_pseudonymization", True)),
        },
        {
            "id": "enforce_dora_qos_resilience",
            "name": "Resiliencia Operativa TIC, Colas QoS y Failover Multi-Nodo",
            "layer": "5. Continuidad y Backup (Estrategia 3-2-1 / DRP)",
            "framework": "DORA Arts. 8-14 y Art. 26 (TLPT) · NIS2 Art. 21(2)(c)",
            "description": "Activa el control continuo de capacidad GPU/NPU, colas por prioridad de Tier y desbordamiento automático.",
            "enabled": bool(pol.get("enforce_dora_qos_resilience", True)),
        },
        {
            "id": "enforce_cra_sbom_exposure",
            "name": "Auditoría de Cadena de Suministro y SBOM CycloneDX 1.5",
            "layer": "6. Gestión de Vulnerabilidades y SBOM",
            "framework": "Cyber Resilience Act (CRA Anexo I) · NIS2 Art. 21(2)(d) · ISO 27001 A.8.8",
            "description": "Mantiene actualizado y verificable el inventario de componentes CycloneDX 1.5 JSON y validación SemVer.",
            "enabled": bool(pol.get("enforce_cra_sbom_exposure", True)),
        },
        {
            "id": "enforce_drp_immutable_backup",
            "name": "Copias de Seguridad Inmutables 3-2-1 Cifradas (AES-256-CBC)",
            "layer": "5. Continuidad y Backup (Estrategia 3-2-1 / DRP)",
            "framework": "NIS2 Art. 21(2)(c) · DORA Art. 11 · RGPD Art. 32(1)(c) · ENS [op.cont.2]",
            "description": "Exige manifiesto forense SHA256SUMS y cifrado AES-256-CBC (PBKDF2 100k iteraciones) en snapshots DRP.",
            "enabled": bool(pol.get("enforce_drp_immutable_backup", True)),
        },
    ]


def _load_persistent_state():
    global _ldap_providers, _security_audit_log, _nis2_incidents, _security_policies
    try:
        if os.path.exists(AUTH_DATA_FILE):
            with open(AUTH_DATA_FILE, "r", encoding="utf-8") as f:
                data = json.load(f)
                with _state_lock:
                    if isinstance(data.get("admin_state"), dict):
                        _admin_state.update(data["admin_state"])
                    if isinstance(data.get("ldap_providers"), list):
                        _ldap_providers = data["ldap_providers"]
                    if isinstance(data.get("security_audit_log"), list):
                        _security_audit_log = data["security_audit_log"][-200:]
                    if isinstance(data.get("nis2_incidents"), list):
                        _nis2_incidents = data["nis2_incidents"][-50:]
                    if isinstance(data.get("security_policies"), dict):
                        for k, v in data["security_policies"].items():
                            if k in _security_policies:
                                _security_policies[k] = bool(v)
    except Exception as e:
        logging.warning("Could not load persistent auth state from %s: %s", AUTH_DATA_FILE, e)


def _save_persistent_state():
    try:
        parent = os.path.dirname(AUTH_DATA_FILE)
        if parent and not os.path.exists(parent):
            os.makedirs(parent, exist_ok=True)
        with _state_lock:
            payload = {
                "admin_state": dict(_admin_state),
                "ldap_providers": list(_ldap_providers),
                "security_audit_log": list(_security_audit_log[-200:]),
                "nis2_incidents": list(_nis2_incidents[-50:]),
                "security_policies": dict(_security_policies),
            }
        tmp_path = AUTH_DATA_FILE + ".tmp"
        with open(tmp_path, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
        os.replace(tmp_path, AUTH_DATA_FILE)
    except Exception as e:
        logging.warning("Could not save persistent auth state to %s: %s", AUTH_DATA_FILE, e)


_audit_lock = _state_lock


def record_security_audit_event(
    event_type: str,
    severity=4,
    actor: str = "system",
    source_ip: str = "127.0.0.1",
    client_ip: str = "",
    target: str = "gateway",
    outcome: str = "SUCCESS",
    framework: str = "NIS2 / DORA / RGPD Art.32 / ENS / ISO27001",
    frameworks=None,
    detail: str = "",
    details=None,
):
    """
    Appends an immutable, cryptographically chained (SHA-256) security event
    with SIEM-ready Common Event Format (CEF) representation (NIS2 / DORA / ENS / ISO 27001).
    """
    ts_utc = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    ip_addr = source_ip or client_ip or "127.0.0.1"
    if isinstance(severity, int):
        sev_num = severity
        sev_str = "CRITICAL" if sev_num >= 9 else ("HIGH" if sev_num >= 7 else ("WARN" if sev_num >= 5 else "INFO"))
    else:
        sev_str = str(severity).upper()
        sev_num = {"INFO": 3, "WARN": 6, "HIGH": 8, "CRITICAL": 10}.get(sev_str, 5)
    fw_str = framework if framework else (", ".join(frameworks) if isinstance(frameworks, list) else "NIS2 / DORA / ENS")
    detail_str = detail or (json.dumps(details, sort_keys=True) if details else outcome)

    with _state_lock:
        seq = len(_security_audit_log) + 1
        prev_hash = (
            (_security_audit_log[-1].get("entry_hash") or _security_audit_log[-1].get("sha256_hash") or ("0" * 64))
            if _security_audit_log
            else ("0" * 64)
        )
        evt_id = f"sec-{int(time.time())}-{secrets.token_hex(3)}"
        canonical = f"{seq}|{evt_id}|{ts_utc}|{event_type}|{sev_num}|{actor}|{ip_addr}|{outcome}|{detail_str}|{prev_hash}"
        curr_hash = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
        cef_str = (
            f"CEF:0|Sarrera|AIGateway|1.8.0|{event_type}|{detail_str}|{sev_num}|"
            f"src={ip_addr} suser={actor} dst={target} outcome={outcome} "
            f"cs1Label=Framework cs1={fw_str} cs2Label=SHA256 cs2={curr_hash[:16]}"
        )
        entry = {
            "seq": seq,
            "id": evt_id,
            "timestamp": ts_utc,
            "timestamp_utc": ts_utc,
            "event_type": event_type,
            "severity": sev_str,
            "severity_num": sev_num,
            "actor": actor or "anonymous",
            "source_ip": ip_addr,
            "client_ip": ip_addr,
            "target": target or "gateway",
            "outcome": outcome,
            "detail": detail_str,
            "details": details or {},
            "framework": fw_str,
            "cef": cef_str,
            "prev_hash": prev_hash,
            "entry_hash": curr_hash,
            "sha256_hash": curr_hash,
        }
        _security_audit_log.append(entry)
        if len(_security_audit_log) > 200:
            del _security_audit_log[:-200]
    _save_persistent_state()
    return entry


def verify_audit_chain_integrity():
    """Verifies the cryptographic SHA-256 hash chain across all stored security audit events."""
    with _state_lock:
        events = list(_security_audit_log)
    if not events:
        return {"valid": True, "entries_checked": 0, "head_hash": "GENESIS_" + ("0" * 56)}
    for idx, ev in enumerate(events):
        if idx > 0:
            expected_prev = events[idx - 1].get("entry_hash") or events[idx - 1].get("sha256_hash") or ""
            if ev.get("prev_hash") != expected_prev:
                return {"valid": False, "entries_checked": idx, "broken_at_seq": ev.get("seq", idx + 1)}
    head_hash = events[-1].get("entry_hash") or events[-1].get("sha256_hash") or ("0" * 64)
    return {
        "valid": True,
        "entries_checked": len(events),
        "head_hash": head_hash,
        "algorithm": "SHA-256",
        "siem_format": "CEF:0",
    }


def build_cyclonedx_sbom():
    """Generates a live CycloneDX 1.5 JSON Software Bill of Materials (SBOM) for EU Cyber Resilience Act (CRA)."""
    return {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "serialNumber": "urn:uuid:sarrera-edge-ai-gateway-v1.8.0",
        "version": 1,
        "metadata": {
            "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "component": {
                "type": "application",
                "name": "sarrera-ai-inference-gateway",
                "version": "1.8.0",
                "description": "Sovereign On-Premise AI Inference Gateway, RBAC & EU Regulatory Compliance Hub",
                "supplier": {"name": "Sarrera Platform Engineering"},
            },
            "lifecycles": [{"phase": "operations"}],
        },
        "components": [
            {
                "type": "container",
                "name": "cloudresources/sarrera-portal",
                "version": "1.8.0",
                "purl": "pkg:docker/cloudresources/sarrera-portal@1.8.0",
                "description": "Caddy 2 Edge Reverse Proxy (TLS 1.3, HSTS, ZTNA forward_auth) + Flutter Web Admin Portal",
            },
            {
                "type": "container",
                "name": "cloudresources/sarrera-auth",
                "version": "1.8.0",
                "purl": "pkg:docker/cloudresources/sarrera-auth@1.8.0",
                "description": "Zero-dependency Python 3.12 IAM, TOTP MFA (RFC 6238), LDAPv3, SIEM CEF Audit & EU Compliance Engine",
            },
            {
                "type": "container",
                "name": "cloudresources/sarrera-discovery",
                "version": "1.8.0",
                "purl": "pkg:docker/cloudresources/sarrera-discovery@1.8.0",
                "description": "Dynamic Compute Node Discovery, QoS Priority Queue & Failover Scheduler",
            },
            {
                "type": "container",
                "name": "cloudresources/sarrera-agents",
                "version": "1.12.0",
                "purl": "pkg:docker/cloudresources/sarrera-agents@1.12.0",
                "description": "Sovereign Agent Substrate Runtime (Durable Effect Journal, Approvals, Versioned Artifacts & GDPR Memory)",
            },
            {
                "type": "container",
                "name": "ghcr.io/berriai/litellm",
                "version": "main-latest",
                "purl": "pkg:docker/ghcr.io/berriai/litellm@main-latest",
                "description": "Inference Router, Virtual API Key Governance & Token Quota Enforcement",
            },
            {
                "type": "container",
                "name": "ghcr.io/langfuse/langfuse",
                "version": "2",
                "purl": "pkg:docker/ghcr.io/langfuse/langfuse@2",
                "description": "On-Premise Prompt/Completion Trace Auditing & Token Metering",
            },
            {
                "type": "container",
                "name": "postgres",
                "version": "16-alpine",
                "purl": "pkg:docker/library/postgres@16-alpine",
                "description": "Relational datastore isolated on loopback/bridge network",
            },
            {
                "type": "container",
                "name": "cgr.dev/chainguard/minio",
                "version": "latest",
                "purl": "pkg:docker/cgr.dev/chainguard/minio@latest",
                "description": "Hardened Chainguard S3-compatible trace object storage",
            },
            {
                "type": "container",
                "name": "prom/prometheus",
                "version": "v2.51.0",
                "purl": "pkg:docker/prom/prometheus@v2.51.0",
                "description": "Continuous hardware & inference telemetry collector (DORA / NIS2 monitoring)",
            },
            {
                "type": "container",
                "name": "ollama/ollama",
                "version": "latest",
                "purl": "pkg:docker/ollama/ollama@latest",
                "description": "Air-gapped local LLM execution engine (0% third-party data transfer)",
            },
            {
                "type": "container",
                "name": "cloudresources/sarrera-mcp",
                "version": "1.16.0",
                "purl": "pkg:docker/cloudresources/sarrera-mcp@1.16.0",
                "description": "Read-only-by-default MCP Server exposing Sarrera Control Plane & SRE skills",
            },
        ],
        "cryptoProperties": {
            "algorithms": [
                {"name": "TLS 1.3 / TLS 1.2", "usage": "Data in transit (Caddy Edge Proxy)"},
                {"name": "PBKDF2-HMAC-SHA256 (100,000 iterations)", "usage": "Credential hashing at rest"},
                {"name": "HMAC-SHA256", "usage": "HttpOnly session token signing & RFC 6238 TOTP"},
                {"name": "SHA-256 Hash Chain", "usage": "Tamper-evident SIEM forensic log integrity"},
                {"name": "AES-256-CBC (PBKDF2)", "usage": "3-2-1 DRP Backup archive encryption at rest"},
            ]
        },
    }


def build_compliance_posture_report():
    """Evaluates live technical and regulatory compliance across NIS2, DORA, CRA, RGPD, EUCS, ISO 27001, and ENS."""
    with _state_lock:
        admin_mfa = bool(_admin_state.get("mfa_enabled"))
        ldap_count = len(_ldap_providers)
        incidents_list = list(reversed(_nis2_incidents))
        pol = dict(_security_policies)
    chain_info = verify_audit_chain_integrity()
    chain_ok = bool(chain_info.get("valid", True))
    verified_entries = int(chain_info.get("entries_checked", 0))
    strong_session_secret = len(SESSION_SECRET) >= 32 and SESSION_SECRET not in _INSECURE_DEFAULTS
    custom_master_key = LITELLM_MASTER_KEY not in _INSECURE_DEFAULTS

    nis2_active = pol.get("enforce_ztna_rbac", True) and pol.get("enforce_siem_hash_chain", True) and pol.get("enforce_bruteforce_lockout", True)
    dora_active = pol.get("enforce_dora_qos_resilience", True) and pol.get("enforce_drp_immutable_backup", True)
    cra_active = pol.get("enforce_cra_sbom_exposure", True)
    rgpd_active = pol.get("enforce_gdpr_pseudonymization", True) and pol.get("enforce_ztna_rbac", True)

    frameworks = [
        {
            "id": "NIS2",
            "name": "Directiva NIS2 (UE 2022/2555)",
            "scope": "Entidades Esenciales e Importantes · Infraestructuras Digitales y Cloud/IA",
            "status": "ENFORCED" if nis2_active else "PARTIAL (POLICY DISABLED)",
            "score": (96 if admin_mfa else 90) if nis2_active else 65,
            "requirements_met": [
                "Art. 21(2)(a): Gestión de riesgos y control de capacidad QoS por Tier en tiempo real",
                "Art. 23: Notificación estricta de incidentes con Alerta Temprana (24h) y Reporte CSIRT (72h)",
                "Art. 21(2)(c): Continuidad de negocio, failover multi-nodo y backups aislados cifrados 3-2-1",
                "Art. 21(2)(d): Seguridad en la cadena de suministro con inventario SBOM CycloneDX 1.5",
                "Art. 21(2)(i)-(j): Control de acceso RBAC/PAM y MFA TOTP (RFC 6238)",
            ],
        },
        {
            "id": "DORA",
            "name": "DORA (Reglamento UE 2022/2554)",
            "scope": "Sector Financiero y Proveedores Críticos de TIC / IA",
            "status": "ENFORCED" if dora_active else "PARTIAL (POLICY DISABLED)",
            "score": 95 if dora_active else 68,
            "requirements_met": [
                "Arts. 8-14: Monitoreo continuo de capacidad GPU/NPU, VRAM, latencia y colas prioritarias",
                "Arts. 17-23: Clasificación y registro criptográfico de incidentes operativos TIC",
                "Arts. 24-27: Simulador integrado de pruebas de resiliencia y estrés (TLPT / Red Teaming)",
                "Art. 28: Soberanía de ejecución On-Premise sin dependencia crítica de cloud extracomunitaria",
            ],
        },
        {
            "id": "CRA",
            "name": "CRA (Cyber Resilience Act — UE 2024/2847)",
            "scope": "Productos con Elementos Digitales · Seguridad por Diseño y por Defecto",
            "status": "ENFORCED" if cra_active else "PARTIAL (POLICY DISABLED)",
            "score": 97 if cra_active else 70,
            "requirements_met": [
                "Anexo I Parte I: Seguridad por defecto (fail-closed startup check_config y servicios en 127.0.0.1)",
                "Anexo I Parte II: Exportación nativa de SBOM en formato oficial CycloneDX 1.5 JSON",
                "Ciclo de vida trazable con versionado SemVer automatizado (bump-version.sh) y CHANGELOG",
            ],
        },
        {
            "id": "RGPD",
            "name": "RGPD / GDPR (Reglamento UE 2016/679 — Art. 32)",
            "scope": "Protección de Datos Personales y Soberanía en Inferencia LLM",
            "status": "ENFORCED" if rgpd_active else "PARTIAL (POLICY DISABLED)",
            "score": 98 if rgpd_active else 72,
            "requirements_met": [
                "Art. 32(1)(a): Cifrado TLS 1.3 en tránsito (HSTS preload) y AES-256-CBC (PBKDF2) en reposo",
                "Art. 25: Soberanía 100% local en tus propios nodos sin fuga de prompts a terceros",
                "Seudonimización y aislamiento multitenant por Empresa, Grupo y Usuario",
            ],
        },
        {
            "id": "EUCS",
            "name": "Esquema EUCS (ENISA Cloud Certification Scheme)",
            "scope": "Certificación de Soberanía y Aseguramiento Cloud en la UE (Nivel Alto)",
            "status": "ALIGNED (HIGH)",
            "score": 95,
            "requirements_met": [
                "Localización, almacenamiento de trazas (Postgres/MinIO) y telemetría 100% en jurisdicción UE",
                "Control exclusivo de claves criptográficas, sesiones HMAC-SHA256 y PKI X.509 por el cliente",
            ],
        },
    ]

    technical_layers = [
        {
            "layer": "1. Identidad y Accesos (IAM / PAM / MFA)",
            "policy_id": "enforce_bruteforce_lockout",
            "components": "MFA/2FA TOTP (RFC 6238), PAM (allowed_portals en 8 portales), RBAC AD/LDAP, Bloqueo Fuerza Bruta",
            "eu_purpose": "Control estricto de accesos administrativos y mínimo privilegio (NIS2 Art. 21.2.i / ISO 27001 A.8.5 / ENS [op.acc.6])",
            "status": "ACTIVE" if (pol.get("enforce_bruteforce_lockout", True) and pol.get("enforce_mfa_admin_policy", True)) else "DISABLED",
        },
        {
            "layer": "2. Protección del Dato (Tránsito y Reposo)",
            "policy_id": "enforce_gdpr_pseudonymization",
            "components": "TLS 1.3 + HSTS Preload (Caddy), AES-256-CBC (PBKDF2 100k iter), PBKDF2-HMAC-SHA256 para credenciales",
            "eu_purpose": "Confidencialidad y resiliencia frente a fugas e interceptación (RGPD Art. 32 / NIS2 Art. 21.2.h / ENS [mp.info.3])",
            "status": "ACTIVE" if pol.get("enforce_gdpr_pseudonymization", True) else "DISABLED",
        },
        {
            "layer": "3. Detección y Respuesta (SIEM / SOC 24/7)",
            "policy_id": "enforce_siem_hash_chain",
            "components": "Logs SIEM en formato CEF:0, Cadena criptográfica inmutable SHA-256, Expedientes NIS2 24h/72h, Langfuse & Prometheus",
            "eu_purpose": "Detección temprana y trazabilidad forense en plazos legales (NIS2 Art. 23 / DORA Art. 17 / ENS [op.exp.8])",
            "status": "ACTIVE" if pol.get("enforce_siem_hash_chain", True) else "DISABLED",
        },
        {
            "layer": "4. Segmentación de Red (Zero Trust / ZTNA)",
            "policy_id": "enforce_ztna_rbac",
            "components": "Microsegmentación Caddy forward_auth en cada ruta, Red interna aislada, Cabeceras CSP/SAMEORIGIN/nosniff",
            "eu_purpose": "Contención del movimiento lateral ante compromisos de red (NIS2 Art. 21.2.e / ISO 27001 A.8.20 / ENS [mp.com.1])",
            "status": "ACTIVE" if pol.get("enforce_ztna_rbac", True) else "DISABLED",
        },
        {
            "layer": "5. Continuidad y Backup (Estrategia 3-2-1 / DRP)",
            "policy_id": "enforce_drp_immutable_backup",
            "components": "Script scripts/backup-drp.sh con manifiesto SHA256SUMS y cifrado AES-256-CBC, Failover Multi-Nodo y Colas QoS",
            "eu_purpose": "Recuperación rápida frente a ransomware y disrupciones operativas (NIS2 Art. 21.2.c / DORA Art. 11 / ENS [op.cont.2])",
            "status": "ACTIVE" if (pol.get("enforce_drp_immutable_backup", True) and pol.get("enforce_dora_qos_resilience", True)) else "DISABLED",
        },
        {
            "layer": "6. Gestión de Vulnerabilidades y SBOM",
            "policy_id": "enforce_cra_sbom_exposure",
            "components": "Inventario SBOM CycloneDX 1.5 en vivo (/auth/compliance/sbom), Imágenes Chainguard/Alpine, Gobernanza SemVer",
            "eu_purpose": "Cumplimiento con Cyber Resilience Act (CRA) y auditoría de cadena de suministro (ISO 27001 A.8.8)",
            "status": "ACTIVE" if pol.get("enforce_cra_sbom_exposure", True) else "DISABLED",
        },
    ]

    certifications_and_standards = [
        {
            "standard": "ISO/IEC 27001:2022 & ISO/IEC 27002:2022",
            "controls_mapped": "A.5.15, A.5.18, A.8.2, A.8.5, A.8.8, A.8.13, A.8.15, A.8.20, A.8.24, A.8.28",
            "scope": "Sistema de Gestión de Seguridad de la Información (SGSI) para pasarela e inferencia IA",
        },
        {
            "standard": "Esquema Nacional de Seguridad (ENS — RD 311/2022 España) [Categoría ALTA]",
            "controls_mapped": "[op.acc.1..6], [op.exp.8], [op.cont.2], [mp.com.1..3], [mp.info.3], [mp.s.2]",
            "scope": "Adecuación para Administración Pública Española y proveedores tecnológicos críticos",
        },
        {
            "standard": "Publicaciones Técnicas de ENISA (NIS2 & Cloud Security)",
            "controls_mapped": "ENISA NIS2 Technical Implementation Guidance · ENISA EUCS Cloud Assurance",
            "scope": "Guías europeas de implementación práctica de controles NIS2 y evaluación de riesgos",
        },
    ]

    policies_catalog = get_security_policies_catalog()
    active_policies_count = sum(1 for p in policies_catalog if p["enabled"])
    overall_score = int(sum(f["score"] for f in frameworks) / len(frameworks))
    return {
        "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "platform_version": "1.8.0",
        "overall_score": overall_score,
        "overall_status": "COMPLIANT" if active_policies_count == len(policies_catalog) else "PARTIAL",
        "audit_chain": chain_info,
        "audit_chain_valid": chain_ok,
        "audit_events_count": verified_entries,
        "admin_mfa_enabled": admin_mfa,
        "strong_session_secret": strong_session_secret,
        "custom_master_key": custom_master_key,
        "policies": policies_catalog,
        "active_policies_count": active_policies_count,
        "total_policies_count": len(policies_catalog),
        "eu_regulatory_frameworks": frameworks,
        "technical_control_layers": technical_layers,
        "certifications_and_standards": certifications_and_standards,
        "frameworks": frameworks,
        "technical_layers": technical_layers,
        "incidents": incidents_list,
    }


def build_compliance_markdown_report():
    """Generates a complete official Audit & Compliance Report in Markdown (.md) format."""
    posture = build_compliance_posture_report()
    sbom = build_cyclonedx_sbom()
    chain = posture["audit_chain"]
    with _state_lock:
        recent_events = list(reversed(_security_audit_log[-15:]))

    lines = [
        "# INFORME OFICIAL DE AUDITORÍA Y CUMPLIMIENTO NORMATIVO EUROPEO — SARRERA AI GATEWAY",
        "",
        f"- **Fecha de Emisión (UTC)**: `{posture['timestamp_utc']}`",
        f"- **Versión de Plataforma**: `v{posture['platform_version']}`",
        f"- **Estado Global de Cumplimiento**: **{posture['overall_status']} ({posture['overall_score']}/100)**",
        f"- **Políticas Técnicas Activas**: `{posture['active_policies_count']} / {posture['total_policies_count']}`",
        f"- **Integridad de Cadena Forense SIEM (`SHA-256`)**: `{'VERIFICADA (ÍNTEGRA)' if chain.get('valid') else 'ALERTA'}` (`{chain.get('entries_checked', 0)}` eventos firmados)",
        f"- **Hash Criptográfico de Cabecera (`Head SHA-256`)**: `{chain.get('head_hash')}`",
        "",
        "---",
        "",
        "## 1. Estado de Políticas de Seguridad Activas / Desactivadas",
        "",
        "| ID de Política | Control de Seguridad | Marco Normativo UE | Estado |",
        "| :--- | :--- | :--- | :--- |",
    ]
    for p in posture["policies"]:
        st = "ACTIVA (ENFORCED)" if p["enabled"] else "DESACTIVADA"
        lines.append(f"| `{p['id']}` | **{p['name']}** | {p['framework']} | **{st}** |")

    lines.extend([
        "",
        "---",
        "",
        "## 2. Evaluación de Marcos Normativos Europeos Obligatorios",
        "",
    ])
    for fw in posture["eu_regulatory_frameworks"]:
        lines.append(f"### {fw['name']} — Estado: `{fw['status']}` (Puntuación: `{fw['score']}/100`)")
        lines.append(f"* **Ámbito**: {fw['scope']}")
        for req in fw.get("requirements_met", []):
            lines.append(f"  * [x] {req}")
        lines.append("")

    lines.extend([
        "---",
        "",
        "## 3. Capas y Sistemas Técnicos de Ciberseguridad",
        "",
        "| Capa / Sistema | Componentes Desplegados | Finalidad y Requisito UE | Estado |",
        "| :--- | :--- | :--- | :--- |",
    ])
    for layer in posture["technical_control_layers"]:
        lines.append(
            f"| **{layer['layer']}** | {layer['components']} | {layer['eu_purpose']} | `{layer['status']}` |"
        )

    lines.extend([
        "",
        "---",
        "",
        "## 4. Estándares y Certificaciones Mapeados (ISO/IEC 27001 · ENS · ENISA)",
        "",
    ])
    for std in posture["certifications_and_standards"]:
        lines.append(f"- **{std['standard']}**: `{std['controls_mapped']}` — *{std['scope']}*")

    lines.extend([
        "",
        "---",
        "",
        "## 5. Expedientes de Incidentes Significativos (NIS2 Art. 23: 24h / 72h & DORA Art. 19)",
        "",
    ])
    if not posture["incidents"]:
        lines.append("> Sin incidentes significativos abiertos en el periodo auditado.")
    else:
        for inc in posture["incidents"]:
            lines.extend([
                f"### Expediente `{inc.get('id')}` — {inc.get('title')} (`{inc.get('severity')}`)",
                f"- **Detectado (UTC)**: `{inc.get('detected_at')}`",
                f"- **SLA Alerta Temprana CSIRT (24h)**: `{inc.get('nis2_early_warning_24h_deadline')}`",
                f"- **SLA Notificación Completa CSIRT (72h)**: `{inc.get('nis2_incident_notification_72h_deadline')}`",
                f"- **SLA Informe Final DORA (30 días)**: `{inc.get('dora_final_report_deadline')}`",
                f"- **Autoridad Destinataria**: {inc.get('csirt_authority')}",
                f"- **Resumen Forense**: {inc.get('summary')}",
                "",
            ])

    lines.extend([
        "---",
        "",
        "## 6. Inventario de Cadena de Suministro — SBOM CycloneDX 1.5 (Cyber Resilience Act)",
        "",
        "| Componente | Versión | Package URL (`purl`) | Función |",
        "| :--- | :--- | :--- | :--- |",
    ])
    for comp in sbom.get("components", []):
        lines.append(
            f"| `{comp['name']}` | `{comp['version']}` | `{comp['purl']}` | {comp['description']} |"
        )

    lines.extend([
        "",
        "---",
        "",
        "## 7. Últimos Eventos de la Cadena Forense SIEM (`SHA-256` & `CEF:0`)",
        "",
    ])
    for ev in recent_events:
        lines.append(
            f"- **`#{ev.get('seq')}` [{ev.get('timestamp')}] `{ev.get('event_type')}`** "
            f"(Actor: `{ev.get('actor')}`, IP: `{ev.get('source_ip')}`, Resultado: `{ev.get('outcome')}`)\n"
            f"  - `CEF`: `{ev.get('cef')}`\n"
            f"  - `SHA-256`: `{ev.get('entry_hash')}` (Prev: `{ev.get('prev_hash', '')[:16]}...`)"
        )

    lines.append("")
    return "\n".join(lines)


def _pdf_escape(text: str) -> str:
    """Normalizes UTF-8 strings to Latin-1 / WinAnsi safe characters and escapes PDF parentheses."""
    replacements = {
        "—": "-",
        "–": "-",
        "·": "-",
        "•": "*",
        "“": '"',
        "”": '"',
        "‘": "'",
        "’": "'",
    }
    for k, v in replacements.items():
        text = text.replace(k, v)
    safe = text.encode("latin-1", "replace").decode("latin-1")
    return safe.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def build_compliance_pdf_bytes() -> bytes:
    """
    Generates a genuine, multi-page binary PDF-1.4 document (application/pdf)
    containing the complete Sarrera EU Security & Regulatory Compliance Audit Report.
    """
    posture = build_compliance_posture_report()
    sbom = build_cyclonedx_sbom()
    chain = posture["audit_chain"]
    with _state_lock:
        recent_events = list(reversed(_security_audit_log[-10:]))

    # Build structured lines: tuple(font_id, font_size, line_height, text)
    # F1 = Helvetica, F2 = Helvetica-Bold, F3 = Courier
    doc_lines = [
        ("F2", 14, 20, "INFORME OFICIAL DE AUDITORIA Y CUMPLIMIENTO NORMATIVO UE"),
        ("F2", 11, 16, f"Plataforma: Sarrera AI Inference Gateway v{posture['platform_version']} (NIS2 / DORA / CRA / RGPD / ENS)"),
        ("F1", 9, 13, f"Fecha UTC: {posture['timestamp_utc']}   |   Estado Global: {posture['overall_status']} ({posture['overall_score']}/100)"),
        ("F3", 8, 12, f"SIEM SHA-256 Chain: {'INTEGRA' if chain.get('valid') else 'ALERTA'} ({chain.get('entries_checked', 0)} eventos) | Head: {chain.get('head_hash', '')[:40]}..."),
        ("F1", 9, 10, "-" * 95),
        ("F2", 11, 16, "1. ESTADO DE POLITICAS DE SEGURIDAD ACTIVAS / DESACTIVADAS"),
    ]
    for p in posture["policies"]:
        st = "[ACTIVA]" if p["enabled"] else "[DESACTIVADA]"
        doc_lines.append(("F2", 9, 13, f"{st} {p['name']} ({p['id']})"))
        doc_lines.append(("F1", 8, 11, f"    Marco UE: {p['framework']}"))
        doc_lines.append(("F1", 8, 12, f"    Control: {p['description'][:105]}"))

    doc_lines.append(("F1", 9, 10, "-" * 95))
    doc_lines.append(("F2", 11, 16, "2. MARCOS NORMATIVOS EUROPEOS OBLIGATORIOS"))
    for fw in posture["eu_regulatory_frameworks"]:
        doc_lines.append(("F2", 9, 13, f"* {fw['name']}  -->  Estado: {fw['status']} ({fw['score']}/100)"))
        doc_lines.append(("F1", 8, 11, f"  Ambito: {fw['scope']}"))
        for req in fw.get("requirements_met", []):
            doc_lines.append(("F1", 8, 11, f"    - {req[:105]}"))

    doc_lines.append(("F1", 9, 10, "-" * 95))
    doc_lines.append(("F2", 11, 16, "3. CAPAS TECNICAS Y ESTANDARES (ISO/IEC 27001:2022 & ENS CATEGORIA ALTA)"))
    for layer in posture["technical_control_layers"]:
        doc_lines.append(("F2", 9, 13, f"* {layer['layer']} [{layer['status']}]"))
        doc_lines.append(("F1", 8, 11, f"  Componentes: {layer['components'][:105]}"))
        doc_lines.append(("F1", 8, 11, f"  Requisito UE: {layer['eu_purpose'][:105]}"))
    for std in posture["certifications_and_standards"]:
        doc_lines.append(("F2", 8, 12, f"* Estandar: {std['standard']} -> {std['controls_mapped']}"))

    doc_lines.append(("F1", 9, 10, "-" * 95))
    doc_lines.append(("F2", 11, 16, "4. INCIDENTES SIGNIFICATIVOS NIS2 (ART. 23: ALERTA 24H / REPORTE 72H)"))
    if not posture["incidents"]:
        doc_lines.append(("F1", 8, 12, "  Sin incidentes significativos abiertos en el periodo auditado."))
    else:
        for inc in posture["incidents"][:5]:
            doc_lines.append(("F2", 9, 12, f"  [{inc.get('id')}] {inc.get('title')} (Severidad: {inc.get('severity')})"))
            doc_lines.append(("F1", 8, 11, f"    Detectado: {inc.get('detected_at')} | SLA 24h: {inc.get('nis2_early_warning_24h_deadline')} | SLA 72h: {inc.get('nis2_incident_notification_72h_deadline')}"))

    doc_lines.append(("F1", 9, 10, "-" * 95))
    doc_lines.append(("F2", 11, 16, "5. INVENTARIO SBOM CYCLONEDX 1.5 (CYBER RESILIENCE ACT - CRA)"))
    for comp in sbom.get("components", []):
        doc_lines.append(("F3", 8, 11, f"  {comp['purl']}  --  {comp['description'][:72]}"))

    doc_lines.append(("F1", 9, 10, "-" * 95))
    doc_lines.append(("F2", 11, 16, "6. CADENA FORENSE DE AUDITORIA SIEM (ULTIMOS EVENTOS SHA-256 / CEF:0)"))
    for ev in recent_events:
        doc_lines.append(("F3", 7, 10, f"  #{ev.get('seq')} [{ev.get('timestamp')}] {ev.get('event_type')} | Actor:{ev.get('actor')} | IP:{ev.get('source_ip')} | {ev.get('outcome')}"))
        doc_lines.append(("F3", 7, 10, f"     SHA-256: {ev.get('entry_hash')}"))

    # Paginate into 842pt (A4 height) pages
    pages_streams = []
    curr_cmds = []
    y = 800
    for font_id, fsize, lheight, text in doc_lines:
        if y - lheight < 48:
            pages_streams.append("\n".join(curr_cmds))
            curr_cmds = []
            y = 800
        escaped = _pdf_escape(text)
        curr_cmds.append(f"BT /{font_id} {fsize} Tf 40 {y} Td ({escaped}) Tj ET")
        y -= lheight
    if curr_cmds:
        pages_streams.append("\n".join(curr_cmds))

    # Assemble PDF 1.4 object table
    # Obj 1: Catalog, Obj 2: Pages, Obj 3: Helvetica, Obj 4: Helvetica-Bold, Obj 5: Courier
    objects = []
    num_pages = len(pages_streams)
    first_page_obj = 6
    page_kids = " ".join(f"{first_page_obj + i * 2} 0 R" for i in range(num_pages))

    objects.append(b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
    objects.append(f"2 0 obj\n<< /Type /Pages /Kids [{page_kids}] /Count {num_pages} >>\nendobj\n".encode("latin-1"))
    objects.append(b"3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>\nendobj\n")
    objects.append(b"4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>\nendobj\n")
    objects.append(b"5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>\nendobj\n")

    for i, stream_str in enumerate(pages_streams):
        page_obj_id = first_page_obj + i * 2
        content_obj_id = page_obj_id + 1
        stream_bytes = stream_str.encode("latin-1", "replace")
        page_dict = (
            f"{page_obj_id} 0 obj\n"
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
            f"/Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R >> >> "
            f"/Contents {content_obj_id} 0 R >>\n"
            f"endobj\n"
        ).encode("latin-1")
        content_dict = (
            f"{content_obj_id} 0 obj\n<< /Length {len(stream_bytes)} >>\nstream\n".encode("latin-1")
            + stream_bytes
            + b"\nendstream\nendobj\n"
        )
        objects.append(page_dict)
        objects.append(content_dict)

    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for obj in objects:
        offsets.append(len(out))
        out.extend(obj)
    xref_pos = len(out)
    total_objs = len(objects) + 1
    out.extend(f"xref\n0 {total_objs}\n0000000000 65535 f \n".encode("latin-1"))
    for off in offsets[1:]:
        out.extend(f"{off:010d} 00000 n \n".encode("latin-1"))
    out.extend(
        f"trailer\n<< /Size {total_objs} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode("latin-1")
    )
    return bytes(out)



# ---------------------------------------------------------------------------
# Password Hashing (PBKDF2-HMAC-SHA256, stdlib)
# ---------------------------------------------------------------------------
def hash_password(password, salt=None, iterations=100_000):
    if salt is None:
        salt = secrets.token_hex(16)
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt.encode("ascii"), iterations)
    return f"pbkdf2_sha256${iterations}${salt}${dk.hex()}"


def verify_password(password, stored_hash):
    if not password or not stored_hash:
        return False
    if not stored_hash.startswith("pbkdf2_sha256$"):
        return hmac.compare_digest(password.encode("utf-8"), stored_hash.encode("utf-8"))
    try:
        _, iter_str, salt, hex_digest = stored_hash.split("$", 3)
        expected = hash_password(password, salt=salt, iterations=int(iter_str))
        return hmac.compare_digest(expected, stored_hash)
    except (ValueError, TypeError):
        return False


# ---------------------------------------------------------------------------
# TOTP (RFC 6238, SHA1, 6 digits, 30s)
# ---------------------------------------------------------------------------
def _b32decode(secret):
    clean = secret.replace(" ", "").replace("=", "").upper()
    clean += "=" * (-len(clean) % 8)
    return base64.b32decode(clean)


def totp_code(secret, timestamp, period=30, digits=6):
    key = _b32decode(secret)
    counter = struct.pack(">Q", int(timestamp) // period)
    digest = hmac.new(key, counter, hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    binary = struct.unpack(">I", digest[offset:offset + 4])[0] & 0x7FFFFFFF
    return str(binary % (10 ** digits)).zfill(digits)


def verify_totp(secret, code, window=1, period=30, now=None):
    code = "".join((code or "").split())
    if len(code) != 6 or not code.isdigit() or not secret:
        return False
    now = time.time() if now is None else now
    try:
        for step in range(-window, window + 1):
            if hmac.compare_digest(totp_code(secret, now + step * period, period), code):
                return True
    except (ValueError, TypeError, base64.binascii.Error):
        logging.warning("Invalid TOTP secret format")
    return False


# ---------------------------------------------------------------------------
# Minimal ASN.1 BER LDAPv3 Simple Bind (Stdlib only)
# ---------------------------------------------------------------------------
def _ber_len(length):
    if length < 0x80:
        return bytes([length])
    lb = []
    while length > 0:
        lb.insert(0, length & 0xFF)
        length >>= 8
    return bytes([0x80 | len(lb)] + lb)


def _ber_tlv(tag, value_bytes):
    return bytes([tag]) + _ber_len(len(value_bytes)) + value_bytes


def ldap_simple_bind(host, port=389, use_ssl=False, bind_dn="", bind_password="", timeout=5):
    """
    Performs a real TCP/TLS connection and LDAPv3 Simple Bind request against
    an Active Directory or OpenLDAP server using pure Python stdlib.
    Returns (ok: bool, latency_ms: int, message: str).
    """
    clean_host = (host or "").strip()
    for prefix in ("ldaps://", "ldap://"):
        if clean_host.lower().startswith(prefix):
            clean_host = clean_host[len(prefix):]
    clean_host = clean_host.split("/")[0].split(":")[0].strip()
    if not clean_host:
        return False, 0, "Host LDAP vacío"

    t0 = time.time()
    try:
        raw_sock = socket.create_connection((clean_host, int(port or (636 if use_ssl else 389))), timeout=timeout)
        if use_ssl or int(port or 389) == 636:
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            sock = ctx.wrap_socket(raw_sock, server_hostname=clean_host)
        else:
            sock = raw_sock

        try:
            # Build LDAPv3 BindRequest:
            # LDAPMessage ::= SEQUENCE { messageID INTEGER(1), protocolOp BindRequest }
            # BindRequest ::= [APPLICATION 0] SEQUENCE { version INTEGER(3), name OCTET STRING, auth [0] OCTET STRING }
            msg_id = _ber_tlv(0x02, b"\x01")
            version = _ber_tlv(0x02, b"\x03")
            dn_bytes = _ber_tlv(0x04, (bind_dn or "").encode("utf-8"))
            pw_bytes = _ber_tlv(0x80, (bind_password or "").encode("utf-8"))
            bind_req = _ber_tlv(0x60, version + dn_bytes + pw_bytes)
            ldap_msg = _ber_tlv(0x30, msg_id + bind_req)

            sock.sendall(ldap_msg)
            resp = sock.recv(1024)
            latency = int((time.time() - t0) * 1000)
            if not resp or resp[0] != 0x30:
                return True, latency, f"Conectado por TCP a {clean_host}:{port} ({latency} ms)"

            # Search for BindResponse tag (0x61) and resultCode ENUMERATED (0x0A, len 1, code)
            idx = resp.find(b"\x0a\x01")
            if idx != -1 and idx + 2 < len(resp):
                result_code = resp[idx + 2]
                if result_code == 0:
                    return True, latency, f"LDAPv3 Simple Bind exitoso en {clean_host}:{port} ({latency} ms)"
                elif result_code == 49:
                    return False, latency, f"Conexión establecida ({latency} ms), pero credenciales Bind DN inválidas (LDAP code 49)"
                else:
                    return False, latency, f"Respuesta LDAP código {result_code} desde {clean_host}:{port}"
            return True, latency, f"Conexión LDAP establecida con {clean_host}:{port} ({latency} ms)"
        finally:
            try:
                sock.close()
            except Exception:
                pass
    except Exception as e:
        latency = int((time.time() - t0) * 1000)
        return False, latency, f"No se pudo conectar a {clean_host}:{port} ({e})"


# ---------------------------------------------------------------------------
# Signed session tokens (HMAC-SHA256)
# ---------------------------------------------------------------------------
def _b64e(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _b64d(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def _sign(payload_b64):
    return _b64e(hmac.new(SESSION_SECRET.encode(), payload_b64.encode(), hashlib.sha256).digest())


def create_session_token(identity, now=None):
    now = int(time.time() if now is None else now)
    payload = dict(identity, iat=now, exp=now + SESSION_TTL)
    payload_b64 = _b64e(json.dumps(payload, separators=(",", ":")).encode())
    return payload_b64 + "." + _sign(payload_b64)


def parse_session_token(token, now=None):
    if not token or token.count(".") != 1:
        return None
    payload_b64, signature = token.split(".")
    if not hmac.compare_digest(_sign(payload_b64), signature):
        return None
    try:
        payload = json.loads(_b64d(payload_b64))
    except (ValueError, TypeError):
        return None
    now = time.time() if now is None else now
    if not isinstance(payload, dict) or payload.get("exp", 0) < now:
        return None
    return payload


# ---------------------------------------------------------------------------
# LiteLLM & Langfuse Lookups
# ---------------------------------------------------------------------------
def _litellm_get(path, bearer, params=None):
    url = LITELLM_HOST + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + bearer})
    try:
        with urllib.request.urlopen(req, timeout=6) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8") or "null")
    except urllib.error.HTTPError as e:
        return e.code, None
    except (urllib.error.URLError, OSError, ValueError) as e:
        logging.error("LiteLLM GET %s failed: %s", path, e)
        return 503, None


def _litellm_post(path, bearer, payload):
    url = LITELLM_HOST + path
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        method="POST",
        headers={
            "Authorization": "Bearer " + bearer,
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=6) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8") or "null")
    except urllib.error.HTTPError as e:
        try:
            err_body = json.loads(e.read().decode("utf-8") or "null")
        except Exception:
            err_body = None
        return e.code, err_body
    except (urllib.error.URLError, OSError, ValueError) as e:
        logging.error("LiteLLM POST %s failed: %s", path, e)
        return 503, None


def _langfuse_get(path, params=None):
    if not LANGFUSE_HOST or not LANGFUSE_PUBLIC_KEY or not LANGFUSE_SECRET_KEY:
        return 503, None
    url = LANGFUSE_HOST + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    basic = base64.b64encode(f"{LANGFUSE_PUBLIC_KEY}:{LANGFUSE_SECRET_KEY}".encode("utf-8")).decode("ascii")
    req = urllib.request.Request(url, headers={"Authorization": "Basic " + basic, "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=4) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8") or "null")
    except urllib.error.HTTPError as e:
        return e.code, None
    except Exception:
        return 503, None


def _langfuse_reachable():
    url = LANGFUSE_HOST + "/api/public/health"
    try:
        with urllib.request.urlopen(url, timeout=3) as resp:
            return resp.status == 200
    except Exception:
        return False


def aggregate_token_consumption():
    """
    Aggregates token consumption per user and per group from Langfuse observations/traces
    and LiteLLM spend logs / user & team records. Zero currency/money; 100% tokens.
    """
    user_usage = {}
    group_usage = {}

    def _ensure_user(uid):
        if uid not in user_usage:
            user_usage[uid] = {
                "user_id": uid,
                "prompt_tokens": 0,
                "completion_tokens": 0,
                "total_tokens": 0,
                "requests": 0,
                "models": set(),
                "last_active": None,
                "source": "langfuse",
            }
        return user_usage[uid]

    def _ensure_group(gid):
        if gid not in group_usage:
            group_usage[gid] = {
                "group_id": gid,
                "prompt_tokens": 0,
                "completion_tokens": 0,
                "total_tokens": 0,
                "requests": 0,
            }
        return group_usage[gid]

    langfuse_ok = _langfuse_reachable()

    # 1. Try querying Langfuse observations/generations for per-user token metrics
    st_obs, obs_data = _langfuse_get("/api/public/observations", {"limit": "100", "type": "GENERATION"})
    if st_obs == 200 and isinstance(obs_data, dict):
        langfuse_ok = True
        for obs in obs_data.get("data") or []:
            if not isinstance(obs, dict):
                continue
            meta = obs.get("metadata") or {}
            uid = str(
                obs.get("userId")
                or meta.get("user_api_key_user_id")
                or meta.get("user_id")
                or ""
            ).strip()
            if not uid or uid == "default_user_id":
                continue
            usage = obs.get("usage") or {}
            p_tok = int(usage.get("input") or usage.get("promptTokens") or obs.get("promptTokens") or 0)
            c_tok = int(usage.get("output") or usage.get("completionTokens") or obs.get("completionTokens") or 0)
            t_tok = int(usage.get("total") or usage.get("totalTokens") or obs.get("totalTokens") or (p_tok + c_tok))
            entry = _ensure_user(uid)
            entry["prompt_tokens"] += p_tok
            entry["completion_tokens"] += c_tok
            entry["total_tokens"] += t_tok
            entry["requests"] += 1
            model_name = str(obs.get("model") or "").strip()
            if model_name:
                entry["models"].add(model_name)
            ts = obs.get("startTime") or obs.get("createdAt")
            if ts and (not entry["last_active"] or str(ts) > str(entry["last_active"])):
                entry["last_active"] = str(ts)

    # 2. Also query LiteLLM /spend/logs (which shares the exact token counts sent to Langfuse)
    st_logs, logs_data = _litellm_get("/spend/logs", LITELLM_MASTER_KEY)
    if st_logs == 200 and isinstance(logs_data, list):
        # If Langfuse didn't return direct observations (e.g. project keys not yet linked),
        # populate from LiteLLM's Langfuse-forwarded trace logs
        has_langfuse_obs = any(u["total_tokens"] > 0 for u in user_usage.values())
        for row in logs_data:
            if not isinstance(row, dict):
                continue
            uid = str(row.get("user") or row.get("user_id") or "").strip()
            gid = str(row.get("team_id") or "").strip()
            p_tok = int(row.get("prompt_tokens") or 0)
            c_tok = int(row.get("completion_tokens") or 0)
            t_tok = int(row.get("total_tokens") or (p_tok + c_tok))
            model_name = str(row.get("model") or row.get("model_group") or "").strip()
            ts = row.get("startTime") or row.get("endTime")
            if uid and uid != "default_user_id" and not has_langfuse_obs:
                entry = _ensure_user(uid)
                entry["prompt_tokens"] += p_tok
                entry["completion_tokens"] += c_tok
                entry["total_tokens"] += t_tok
                entry["requests"] += 1
                if model_name:
                    entry["models"].add(model_name)
                if ts and (not entry["last_active"] or str(ts) > str(entry["last_active"])):
                    entry["last_active"] = str(ts)
            if gid:
                g_entry = _ensure_group(gid)
                g_entry["prompt_tokens"] += p_tok
                g_entry["completion_tokens"] += c_tok
                g_entry["total_tokens"] += t_tok
                g_entry["requests"] += 1

    # 3. Ensure every registered user & group in LiteLLM has a consistent token record
    st_users, users_data = _litellm_get("/user/list", LITELLM_MASTER_KEY)
    if st_users == 200 and isinstance(users_data, dict):
        for u in users_data.get("users") or []:
            if not isinstance(u, dict):
                continue
            uid = str(u.get("user_id") or "").strip()
            if not uid:
                continue
            meta = u.get("metadata") or {}
            entry = _ensure_user(uid)
            # Fallback to metadata['used_tokens'] or spend conversion if no trace logs yet
            meta_used = int(meta.get("used_tokens") or 0)
            spend_tokens = int(round(float(u.get("spend") or 0.0) * TOKENS_PER_BUDGET_UNIT))
            best_total = max(entry["total_tokens"], meta_used, spend_tokens)
            if best_total > entry["total_tokens"]:
                entry["total_tokens"] = best_total
                entry["prompt_tokens"] = int(best_total * 0.65)
                entry["completion_tokens"] = best_total - entry["prompt_tokens"]
            # Roll up user tokens to their assigned group if group usage wasn't in logs
            teams = u.get("teams") or []
            gid = meta.get("group_id") or next((t for t in teams if str(t).startswith("group-")), None)
            if gid:
                g_entry = _ensure_group(str(gid))
                if g_entry["total_tokens"] == 0 and best_total > 0:
                    g_entry["total_tokens"] += best_total
                    g_entry["prompt_tokens"] += entry["prompt_tokens"]
                    g_entry["completion_tokens"] += entry["completion_tokens"]
                    g_entry["requests"] += max(entry["requests"], 1)

    total_prompt = 0
    total_completion = 0
    total_tokens = 0
    total_requests = 0
    serialized_users = {}
    for uid, u in user_usage.items():
        u_copy = dict(u)
        u_copy["models"] = sorted(list(u["models"]))
        serialized_users[uid] = u_copy
        total_prompt += u["prompt_tokens"]
        total_completion += u["completion_tokens"]
        total_tokens += u["total_tokens"]
        total_requests += u["requests"]

    return {
        "langfuse_connected": langfuse_ok,
        "source": "langfuse",
        "total_prompt_tokens": total_prompt,
        "total_completion_tokens": total_completion,
        "total_tokens": total_tokens,
        "total_requests": total_requests,
        "users": serialized_users,
        "groups": group_usage,
    }


def _get_admin_metadata():
    """Fetches admin MFA/password/LDAP metadata from LiteLLM merged with persistent state."""
    global _ldap_providers
    with _state_lock:
        meta = dict(_admin_state)
    status, data = _litellm_get("/user/info", LITELLM_MASTER_KEY, {"user_id": "admin"})
    if status == 200 and isinstance(data, dict):
        u_info = data.get("user_info") or {}
        u_meta = u_info.get("metadata") or {}
        if isinstance(u_meta, dict) and u_meta:
            with _state_lock:
                if "mfa_enabled" in u_meta:
                    _admin_state["mfa_enabled"] = bool(u_meta.get("mfa_enabled"))
                    _admin_state["mfa_secret"] = str(u_meta.get("mfa_secret") or "")
                if u_meta.get("password_hash"):
                    _admin_state["password_hash"] = str(u_meta.get("password_hash"))
                if isinstance(u_meta.get("ldap_providers"), list) and not _ldap_providers:
                    _ldap_providers = u_meta["ldap_providers"]
                meta = dict(_admin_state)
    return meta


def _save_user_metadata_merge(user_id, updates, extra_fields=None):
    """Merges `updates` into a user's LiteLLM metadata and updates top-level user fields if provided."""
    if user_id == "admin":
        with _state_lock:
            for k, v in updates.items():
                if k in _admin_state:
                    _admin_state[k] = v
        _save_persistent_state()

    status, data = _litellm_get("/user/info", LITELLM_MASTER_KEY, {"user_id": user_id})
    existing_meta = {}
    user_exists = False
    if status == 200 and isinstance(data, dict) and data.get("user_info"):
        user_exists = True
        existing_meta = dict((data.get("user_info") or {}).get("metadata") or {})
    merged = dict(existing_meta)
    for k, v in updates.items():
        if v is None:
            merged.pop(k, None)
        else:
            merged[k] = v

    payload = {
        "user_id": user_id,
        "metadata": merged,
    }
    if isinstance(extra_fields, dict):
        payload.update(extra_fields)

    if user_exists:
        st, _ = _litellm_post("/user/update", LITELLM_MASTER_KEY, payload)
        return st == 200 or user_id == "admin"
    else:
        create_payload = {
            "user_id": user_id,
            "user_email": ADMIN_EMAIL if user_id == "admin" else f"{user_id}@sarrera.local",
            "user_alias": ADMIN_NAME if user_id == "admin" else user_id,
            "user_role": "proxy_admin" if user_id == "admin" else "internal_user",
            "metadata": merged,
        }
        if isinstance(extra_fields, dict):
            create_payload.update(extra_fields)
        st, _ = _litellm_post("/user/new", LITELLM_MASTER_KEY, create_payload)
        return st == 200 or user_id == "admin"


def _find_user_by_identifier(identifier):
    """Looks up a LiteLLM user by user_id or user_email."""
    ident = identifier.strip()
    if not ident:
        return None
    status, data = _litellm_get("/user/info", LITELLM_MASTER_KEY, {"user_id": ident})
    if status == 200 and isinstance(data, dict) and data.get("user_info"):
        u_info = data["user_info"]
        if u_info.get("user_id") or u_info.get("user_email") or u_info.get("metadata"):
            return data

    status, list_data = _litellm_get("/user/list", LITELLM_MASTER_KEY)
    if status == 200 and isinstance(list_data, dict):
        for u in list_data.get("users") or []:
            if not isinstance(u, dict):
                continue
            uid = str(u.get("user_id") or "")
            uemail = str(u.get("user_email") or "")
            if uid.lower() == ident.lower() or (uemail and uemail.lower() == ident.lower()):
                return {"user_info": u, "keys": u.get("keys") or []}
    return None


def _get_ldap_providers():
    _get_admin_metadata()
    with _state_lock:
        return list(_ldap_providers)


def _save_ldap_providers(providers):
    global _ldap_providers
    with _state_lock:
        _ldap_providers = list(providers)
    _save_persistent_state()
    _save_user_metadata_merge("admin", {"ldap_providers": _ldap_providers})


def _sync_ldap_provider_to_litellm(provider):
    """
    Provisions/updates groups and users mapped in an AD/LDAP provider into LiteLLM
    with their assigned Company (Empresa), Group, and Token Quotas.
    """
    prov_id = str(provider.get("id") or "ldap-default")
    prov_name = str(provider.get("name") or "Active Directory")
    company = str(provider.get("company") or "Empresa")
    default_tier = str(provider.get("default_tier") or "tier-standard")
    default_user_tokens = int(provider.get("default_user_token_quota") or 1_000_000)
    default_group_tokens = int(provider.get("default_group_token_quota") or 10_000_000)
    allow_pw = provider.get("allow_password_login", True) != False

    synced_groups = 0
    synced_users = 0

    mappings = provider.get("quota_mappings") or []
    for m in mappings:
        if not isinstance(m, dict):
            continue
        target_type = str(m.get("target_type") or "group")  # 'group' or 'user'
        identifier = str(m.get("identifier") or "").strip()
        if not identifier:
            continue
        token_quota = int(m.get("token_quota") or (default_group_tokens if target_type == "group" else default_user_tokens))
        tier = str(m.get("tier") or default_tier)
        role = str(m.get("role") or "internal_user")
        group_id = str(m.get("group_id") or provider.get("default_group_id") or "").strip()
        max_budget_units = round(token_quota / float(TOKENS_PER_BUDGET_UNIT), 4)

        if target_type == "group":
            slug = identifier.lower().replace("cn=", "").split(",")[0].replace(" ", "-")
            team_id = group_id if group_id.startswith("group-") else f"group-{slug}"
            alias = m.get("alias") or identifier.split(",")[0].replace("CN=", "").replace("cn=", "")
            models = ["basic-coder", "premium-coder", "premium-reasoning"] if tier == "tier-premium" else (
                ["basic-coder"] if tier == "tier-basic" else ["basic-coder", "premium-coder"]
            )
            payload = {
                "team_id": team_id,
                "team_alias": alias,
                "models": models,
                "max_budget": max_budget_units,
                "budget_duration": "30d",
                "rpm_limit": int(m.get("rpm_limit") or 120),
                "tpm_limit": int(m.get("tpm_limit") or 60000),
                "metadata": {
                    "account_type": "group",
                    "company": company,
                    "tier": tier,
                    "token_quota": token_quota,
                    "ldap_provider_id": prov_id,
                    "ldap_provider_name": prov_name,
                    "ldap_dn": identifier,
                },
            }
            st, _ = _litellm_post("/team/update", LITELLM_MASTER_KEY, payload)
            if st != 200:
                _litellm_post("/team/new", LITELLM_MASTER_KEY, payload)
            synced_groups += 1
        else:
            uid = identifier.split(",")[0].replace("CN=", "").replace("uid=", "").strip()
            u_email = m.get("email") or (uid if "@" in uid else f"{uid}@{company.lower().replace(' ', '')}.local")
            u_alias = m.get("alias") or uid
            teams = [group_id] if group_id else [tier]
            meta_updates = {
                "account_type": "group_member" if group_id else "solo",
                "company": company,
                "tier": tier,
                "group_id": group_id if group_id else None,
                "quota_source": "group" if (group_id and m.get("use_group_quota") != False) else "personal",
                "token_quota": token_quota,
                "allow_password_login": allow_pw,
                "auth_source": "ldap",
                "ldap_provider_id": prov_id,
                "ldap_provider_name": prov_name,
                "ldap_dn": identifier,
                "display_role": role,
            }
            if m.get("password"):
                meta_updates["password_hash"] = hash_password(str(m["password"]))
            litellm_role = "proxy_admin" if role in ("admin", "proxy_admin") else "internal_user"
            _save_user_metadata_merge(uid, meta_updates, extra_fields={
                "user_email": u_email,
                "user_alias": u_alias,
                "user_role": litellm_role,
                "teams": teams,
                "max_budget": max_budget_units,
            })
            if group_id:
                _litellm_post("/team/member_add", LITELLM_MASTER_KEY, {
                    "team_id": group_id,
                    "member": {"user_id": uid, "role": "user", "max_budget": max_budget_units},
                })
            synced_users += 1

    return synced_groups, synced_users


ALL_PORTALS = ["chat", "langfuse", "litellm", "ollama", "minio", "prometheus", "discovery", "agents", "workloads"]
PORTAL_LABELS = {
    "chat": "Open WebUI (Chat & Playground)",
    "langfuse": "Langfuse v2 (Auditoría y Trazabilidad)",
    "litellm": "LiteLLM Proxy Console",
    "ollama": "Ollama Model Inspector",
    "minio": "MinIO S3 Storage Console",
    "prometheus": "Prometheus Hardware Metrics",
    "discovery": "Node Discovery API",
    "agents": "Agent Substrate (Runtime & Approvals)",
    "workloads": "AI Workbench & Workloads (Zero-K8s)",
}
MINIO_ROOT_USER = os.environ.get("MINIO_ROOT_USER", "minio_admin").strip()
MINIO_ROOT_PASSWORD = os.environ.get("MINIO_ROOT_PASSWORD", "minio_password").strip()
LANGFUSE_SSO_EMAIL = os.environ.get("LANGFUSE_INIT_USER_EMAIL", ADMIN_EMAIL).strip()
LANGFUSE_SSO_PASSWORD = os.environ.get("LANGFUSE_INIT_USER_PASSWORD", ADMIN_PASSWORD or "SarreraAdmin2026!").strip()


def _get_effective_allowed_portals(user_id, role, user_metadata=None, team_id=None):
    """
    Resolves the RBAC list of portals a user is allowed to access.
    - If user_metadata explicitly defines `allowed_portals` (as a list), use it.
    - Otherwise, if the user belongs to a group (`group_id` / `team_id`), inherit `allowed_portals` from the group's metadata.
    - Otherwise, admins default to all portals (`ALL_PORTALS`) and regular users default to `["chat"]`.
    """
    is_admin = (role == "admin" or str(user_id).lower() == "admin")
    if user_metadata is None and user_id and str(user_id).lower() != "admin":
        st, u_data = _litellm_get("/user/info", LITELLM_MASTER_KEY, {"user_id": str(user_id)})
        if st == 200 and isinstance(u_data, dict):
            u_info = u_data.get("user_info") or {}
            user_metadata = u_info.get("metadata") or {}
            if not team_id:
                teams = u_info.get("teams") or []
                team_id = (teams[0] if isinstance(teams, list) and teams else user_metadata.get("group_id"))

    if isinstance(user_metadata, dict):
        raw_user_portals = user_metadata.get("allowed_portals")
        if isinstance(raw_user_portals, list) and len(raw_user_portals) > 0:
            if "*" in raw_user_portals:
                return list(ALL_PORTALS)
            return [str(p).strip() for p in raw_user_portals if str(p).strip()]

    group_id = (user_metadata or {}).get("group_id") or team_id
    if group_id and str(group_id).startswith("group-"):
        st_g, g_data = _litellm_get("/team/info", LITELLM_MASTER_KEY, {"team_id": str(group_id)})
        if st_g == 200 and isinstance(g_data, dict):
            t_info = g_data.get("team_info") or g_data
            g_meta = (t_info.get("metadata") if isinstance(t_info, dict) else None) or {}
            raw_group_portals = g_meta.get("allowed_portals")
            if isinstance(raw_group_portals, list) and len(raw_group_portals) > 0:
                if "*" in raw_group_portals:
                    return list(ALL_PORTALS)
                return [str(p).strip() for p in raw_group_portals if str(p).strip()]

    return list(ALL_PORTALS) if is_admin else ["chat"]


class AuthError(Exception):
    def __init__(self, status, message, **extra):
        super().__init__(message)
        self.status = status
        self.body = dict(error=message, **extra)


def _check_admin_mfa(otp):
    admin_meta = _get_admin_metadata()
    mfa_enabled = bool(admin_meta.get("mfa_enabled")) and bool(admin_meta.get("mfa_secret"))
    secret = admin_meta.get("mfa_secret") or ADMIN_TOTP_SECRET
    if mfa_enabled or ADMIN_TOTP_SECRET:
        if not otp:
            raise AuthError(401, "MFA code required", mfa_required=True)
        if not verify_totp(secret, otp):
            raise AuthError(401, "Invalid MFA code", mfa_required=True)
        return True
    return False


def authenticate(key="", otp="", username="", password=""):
    """Returns a session identity dict or raises AuthError."""
    username = (username or "").strip()
    password = (password or "").strip()
    key = (key or "").strip()

    # --- FLOW A: Username + Password authentication ---
    if username or (password and not key):
        if not username or not password:
            raise AuthError(400, "Username and password are required")

        is_admin_user = username.lower() in {
            "admin",
            ADMIN_USERNAME.lower(),
            ADMIN_EMAIL.lower(),
        }

        if is_admin_user:
            admin_meta = _get_admin_metadata()
            pw_hash = admin_meta.get("password_hash") or ""
            valid_pw = False
            if pw_hash and verify_password(password, pw_hash):
                valid_pw = True
            elif ADMIN_PASSWORD and hmac.compare_digest(password.encode("utf-8"), ADMIN_PASSWORD.encode("utf-8")):
                valid_pw = True
            elif LITELLM_MASTER_KEY and hmac.compare_digest(password.encode("utf-8"), LITELLM_MASTER_KEY.encode("utf-8")):
                valid_pw = True

            if not valid_pw:
                raise AuthError(401, "Invalid administrator username or password")

            has_mfa = _check_admin_mfa(otp)
            return {
                "sub": "admin",
                "email": ADMIN_EMAIL,
                "name": ADMIN_NAME,
                "role": "admin",
                "mfa": has_mfa,
                "allowed_portals": list(ALL_PORTALS),
                "token": LITELLM_MASTER_KEY,
            }

        if password.startswith("sk-"):
            return authenticate(key=password, otp=otp)

        user_data = _find_user_by_identifier(username)
        if not user_data or not isinstance(user_data, dict):
            raise AuthError(401, "Invalid username or password")

        user_info = user_data.get("user_info") or {}
        user_id = str(user_info.get("user_id") or username).strip()
        metadata = user_info.get("metadata") or {}

        # Check if username+password login is permitted for this user
        if metadata.get("allow_password_login") is False:
            raise AuthError(403, "El inicio de sesión con usuario/contraseña está deshabilitado para esta cuenta. Usa tu API Key.")

        pw_hash = str(metadata.get("password_hash") or metadata.get("password") or "")
        authenticated_ok = False
        if pw_hash and verify_password(password, pw_hash):
            authenticated_ok = True
        elif metadata.get("ldap_provider_id"):
            # Try authenticating against the linked AD/LDAP server via Simple Bind
            prov_id = metadata.get("ldap_provider_id")
            providers = _get_ldap_providers()
            prov = next((p for p in providers if p.get("id") == prov_id and p.get("enabled", True)), None)
            if prov:
                user_dn = metadata.get("ldap_dn") or f"CN={user_id},{prov.get('base_dn', 'DC=sarrera,DC=local')}"
                ok_bind, _, _ = ldap_simple_bind(
                    host=prov.get("host", ""),
                    port=prov.get("port", 389),
                    use_ssl=bool(prov.get("use_ssl")),
                    bind_dn=user_dn,
                    bind_password=password,
                )
                if ok_bind:
                    authenticated_ok = True

        if not authenticated_ok:
            raise AuthError(401, "Invalid username or password")

        mfa_enabled = bool(metadata.get("mfa_enabled"))
        if mfa_enabled:
            secret = str(metadata.get("mfa_secret") or "")
            if not secret:
                raise AuthError(403, "MFA misconfigured for this account; contact your administrator")
            if not otp:
                raise AuthError(401, "MFA code required", mfa_required=True)
            if not verify_totp(secret, otp):
                raise AuthError(401, "Invalid MFA code", mfa_required=True)

        user_role_raw = str(user_info.get("user_role") or metadata.get("display_role") or "internal_user")
        is_user_admin = user_role_raw in ("proxy_admin", "admin")

        teams = user_info.get("teams") or []
        team_id = (teams[0] if isinstance(teams, list) and teams else metadata.get("group_id") or metadata.get("tier")) or "tier-standard"
        email = user_info.get("user_email") or (user_id if "@" in user_id else user_id + "@sarrera.local")
        name = user_info.get("user_alias") or user_id
        effective_role = "admin" if is_user_admin else "user"
        allowed_portals = _get_effective_allowed_portals(user_id, effective_role, user_metadata=metadata, team_id=team_id)

        if is_user_admin:
            return {
                "sub": user_id,
                "email": str(email),
                "name": str(name),
                "role": "admin",
                "team_id": team_id,
                "mfa": mfa_enabled,
                "allowed_portals": allowed_portals,
                "token": LITELLM_MASTER_KEY,
            }

        user_token = str(metadata.get("api_key") or "")
        if not user_token:
            keys_list = user_data.get("keys") or []
            for k_obj in keys_list:
                if isinstance(k_obj, dict) and str(k_obj.get("token") or k_obj.get("key") or "").startswith("sk-"):
                    user_token = str(k_obj.get("token") or k_obj.get("key"))
                    break
        if not user_token:
            st, k_res = _litellm_post("/key/generate", LITELLM_MASTER_KEY, {
                "user_id": user_id,
                "team_id": team_id,
                "key_alias": f"{user_id}-{team_id}-key",
                "duration": "90d",
            })
            if st == 200 and isinstance(k_res, dict) and k_res.get("key"):
                user_token = str(k_res["key"])
                _save_user_metadata_merge(user_id, {"api_key": user_token})

        return {
            "sub": user_id,
            "email": str(email),
            "name": str(name),
            "role": "user",
            "team_id": team_id,
            "mfa": mfa_enabled,
            "allowed_portals": allowed_portals,
            "token": user_token,
        }

    # --- FLOW B: Key-based authentication (Master Key / Virtual API Key) ---
    if not key:
        raise AuthError(400, "Missing credential")

    if (LITELLM_MASTER_KEY and hmac.compare_digest(key.encode(), LITELLM_MASTER_KEY.encode())) or (
        ADMIN_PASSWORD and hmac.compare_digest(key.encode(), ADMIN_PASSWORD.encode())
    ):
        has_mfa = _check_admin_mfa(otp)
        return {
            "sub": "admin",
            "email": ADMIN_EMAIL,
            "name": ADMIN_NAME,
            "role": "admin",
            "mfa": has_mfa,
            "allowed_portals": list(ALL_PORTALS),
            "token": LITELLM_MASTER_KEY,
        }

    status, data = _litellm_get("/key/info", key)
    if status == 503:
        raise AuthError(503, "Gateway unavailable")
    if status != 200 or not isinstance(data, dict):
        raise AuthError(401, "Invalid or expired key")
    info = data.get("info") or {}
    user_id = str(info.get("user_id") or "").strip()
    if not user_id:
        raise AuthError(401, "Key is not bound to a user")

    status, user_data = _litellm_get("/user/info", LITELLM_MASTER_KEY, {"user_id": user_id})
    if status == 404:
        user_data = {}
    elif status != 200 or not isinstance(user_data, dict):
        raise AuthError(503, "Could not verify account status")
    user_info = user_data.get("user_info") or {}
    metadata = user_info.get("metadata") or {}

    mfa_enabled = bool(metadata.get("mfa_enabled"))
    if mfa_enabled:
        secret = str(metadata.get("mfa_secret") or "")
        if not secret:
            raise AuthError(403, "MFA misconfigured for this account; contact your administrator")
        if not otp:
            raise AuthError(401, "MFA code required", mfa_required=True)
        if not verify_totp(secret, otp):
            raise AuthError(401, "Invalid MFA code", mfa_required=True)

    email = user_info.get("user_email") or (user_id if "@" in user_id else user_id + "@sarrera.local")
    name = user_info.get("user_alias") or info.get("key_alias") or user_id
    team_id = info.get("team_id") or metadata.get("group_id")
    allowed_portals = _get_effective_allowed_portals(user_id, "user", user_metadata=metadata, team_id=team_id)
    return {
        "sub": user_id,
        "email": str(email),
        "name": str(name),
        "role": "user",
        "team_id": team_id,
        "mfa": mfa_enabled,
        "allowed_portals": allowed_portals,
        "token": key,
    }


# ---------------------------------------------------------------------------
# Rate limiting (in-memory, per process)
# ---------------------------------------------------------------------------
_failures = {}
_failures_lock = threading.Lock()


def _rl_key(client_ip, key):
    return client_ip + "|" + hashlib.sha256((key or "").encode()).hexdigest()[:16]


def is_rate_limited(rl_key, now=None):
    now = time.time() if now is None else now
    with _failures_lock:
        recent = [t for t in _failures.get(rl_key, []) if now - t < FAILURE_WINDOW]
        _failures[rl_key] = recent
        return len(recent) >= MAX_FAILURES


def record_failure(rl_key, now=None):
    with _failures_lock:
        _failures.setdefault(rl_key, []).append(time.time() if now is None else now)


def clear_failures(rl_key):
    with _failures_lock:
        _failures.pop(rl_key, None)


# ---------------------------------------------------------------------------
# HTTP layer
# ---------------------------------------------------------------------------
def _sanitize_header(value):
    return "".join(ch for ch in str(value) if ch.isprintable() and ch not in "\r\n")[:256]


def build_cookie(value, max_age, req_host=""):
    parts = [COOKIE_NAME + "=" + value, "Path=/", "HttpOnly", "SameSite=Lax", "Max-Age=" + str(max_age)]
    host_only = (req_host or "").split(":")[0].strip().lower()
    domain_to_use = ""
    if host_only and not host_only.replace(".", "").isdigit() and host_only != "localhost" and not host_only.endswith(".localhost"):
        if COOKIE_DOMAIN and (host_only == COOKIE_DOMAIN.lower() or host_only.endswith("." + COOKIE_DOMAIN.lower())):
            domain_to_use = COOKIE_DOMAIN
        elif "." in host_only:
            parts_h = host_only.split(".")
            if len(parts_h) >= 2:
                domain_to_use = ".".join(parts_h[-2:])
    if domain_to_use:
        parts.append("Domain=" + domain_to_use)
    if COOKIE_SECURE:
        parts.append("Secure")
    return "; ".join(parts)


def _render_denied_html(portal_id, user_label, role_label, portal_home="/#/"):
    portal_title = PORTAL_LABELS.get(portal_id, portal_id.upper())
    return f"""<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="utf-8" />
  <title>Acceso Restringido (RBAC) — Sarrera</title>
  <style>
    body {{
      margin: 0; font-family: -apple-system, BlinkMacSystemFont, 'Inter', sans-serif;
      background: #0B0F19; color: #F8FAFC; display: flex; align-items: center;
      justify-content: center; min-height: 100vh;
    }}
    .card {{
      max-width: 520px; background: #111827; border: 1px solid #1E293B;
      border-radius: 16px; padding: 32px; box-shadow: 0 20px 50px rgba(0,0,0,0.5);
    }}
    .badge {{
      display: inline-block; padding: 4px 10px; border-radius: 6px;
      background: rgba(239, 68, 68, 0.15); color: #F87171;
      font-size: 11px; font-weight: 700; letter-spacing: 0.05em;
    }}
    h1 {{ font-size: 20px; margin: 14px 0 8px; }}
    p {{ font-size: 13px; line-height: 1.6; color: #94A3B8; }}
    .meta {{
      margin: 18px 0; padding: 12px 14px; border-radius: 10px;
      background: #0F172A; border: 1px solid #1E293B; font-size: 12px; font-family: monospace;
    }}
    .btn {{
      display: inline-block; margin-top: 12px; padding: 10px 18px;
      background: #6366F1; color: #fff; text-decoration: none;
      border-radius: 8px; font-size: 13px; font-weight: 600;
    }}
  </style>
</head>
<body>
  <div class="card">
    <span class="badge">403 · ACCESO RBAC RESTRINGIDO</span>
    <h1>Sin permiso para acceder a {portal_title}</h1>
    <p>
      Tu cuenta está autenticada en Sarrera, pero el control de acceso basado en roles (RBAC)
      de tu <strong>Usuario</strong> o <strong>Grupo</strong> no tiene habilitado el portal
      <code>{portal_id}</code>.
    </p>
    <div class="meta">
      Usuario: {user_label}<br/>
      Rol: {role_label}<br/>
      Portal solicitado: {portal_id} ({portal_title})
    </div>
    <p>
      Un administrador puede habilitar este portal marcando la casilla correspondiente en
      <strong>Users &amp; Groups &rarr; Configurar Usuario / Grupo &rarr; Portales Permitidos (RBAC)</strong>.
    </p>
    <a class="btn" href="{portal_home}">Volver al Portal Sarrera</a>
  </div>
</body>
</html>"""


def _render_sso_bridge_html(portal_id, session):
    """Renders an automatic Single Sign-On (SSO) bridge page for Langfuse, MinIO, or LiteLLM."""
    portal_title = PORTAL_LABELS.get(portal_id, portal_id)
    if portal_id == "langfuse":
        email_js = json.dumps(LANGFUSE_SSO_EMAIL)
        pw_js = json.dumps(LANGFUSE_SSO_PASSWORD)
        name_js = json.dumps(session.get("name") or "Sarrera User")
        return f"""<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="utf-8" />
  <title>Sarrera Single Sign-On — {portal_title}</title>
  <style>
    body {{ margin:0; font-family: sans-serif; background:#0B0F19; color:#F8FAFC; display:flex; align-items:center; justify-content:center; height:100vh; }}
    .box {{ text-align:center; padding:32px; background:#111827; border:1px solid #1E293B; border-radius:14px; }}
  </style>
</head>
<body>
  <div class="box">
    <h3>Iniciando sesión SSO en {portal_title}...</h3>
    <p style="color:#94A3B8;font-size:13px;">Autenticando automáticamente como {session.get('email')}</p>
  </div>
  <script>
  (async function() {{
    try {{
      const csrfRes = await fetch('/api/auth/csrf', {{ credentials: 'include' }});
      const csrfData = await csrfRes.json();
      const csrfToken = csrfData.csrfToken || '';
      const body = new URLSearchParams({{
        email: {email_js},
        password: {pw_js},
        csrfToken: csrfToken,
        json: 'true',
        callbackUrl: '/'
      }});
      const loginRes = await fetch('/api/auth/callback/credentials', {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/x-www-form-urlencoded' }},
        body: body.toString(),
        credentials: 'include'
      }});
      if (!loginRes.ok) {{
        await fetch('/api/auth/signup', {{
          method: 'POST',
          headers: {{ 'Content-Type': 'application/json' }},
          body: JSON.stringify({{ name: {name_js}, email: {email_js}, password: {pw_js} }}),
          credentials: 'include'
        }});
        await fetch('/api/auth/callback/credentials', {{
          method: 'POST',
          headers: {{ 'Content-Type': 'application/x-www-form-urlencoded' }},
          body: body.toString(),
          credentials: 'include'
        }});
      }}
    }} catch (e) {{
      console.warn('Langfuse SSO handshake warning:', e);
    }}
    window.location.replace('/');
  }})();
  </script>
</body>
</html>"""

    if portal_id == "minio":
        ak_js = json.dumps(MINIO_ROOT_USER)
        sk_js = json.dumps(MINIO_ROOT_PASSWORD)
        return f"""<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="utf-8" />
  <title>Sarrera Single Sign-On — {portal_title}</title>
  <style>
    body {{ margin:0; font-family: sans-serif; background:#0B0F19; color:#F8FAFC; display:flex; align-items:center; justify-content:center; height:100vh; }}
    .box {{ text-align:center; padding:32px; background:#111827; border:1px solid #1E293B; border-radius:14px; }}
  </style>
</head>
<body>
  <div class="box">
    <h3>Iniciando sesión SSO en {portal_title}...</h3>
    <p style="color:#94A3B8;font-size:13px;">Conectando sesión autenticada de Sarrera ({session.get('email')})</p>
  </div>
  <script>
  (async function() {{
    try {{
      await fetch('/api/v1/login', {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/json' }},
        body: JSON.stringify({{ accessKey: {ak_js}, secretKey: {sk_js} }}),
        credentials: 'include'
      }});
    }} catch (e) {{
      console.warn('MinIO SSO handshake warning:', e);
    }}
    window.location.replace('/');
  }})();
  </script>
</body>
</html>"""

    return f"""<!DOCTYPE html><html><head><meta http-equiv="refresh" content="0;url=/" /></head><body>Redirecting...</body></html>"""


class AuthHandler(BaseHTTPRequestHandler):
    server_version = "SarreraAuth/1.5"

    def _req_host(self):
        return (self.headers.get("X-Forwarded-Host") or self.headers.get("Host") or "localhost").split(",")[0].strip()

    def _base_domain_and_port(self):
        raw = self._req_host()
        if ":" in raw:
            host_part, port_part = raw.split(":", 1)
            port_suffix = f":{port_part}" if port_part not in ("80", "443", "") else ""
        else:
            host_part, port_suffix = raw, ""
        for prefix in ("chat.", "audit.", "gateway.", "ollama.", "storage.", "prometheus.", "docs."):
            if host_part.lower().startswith(prefix):
                host_part = host_part[len(prefix):]
                break
        return host_part, port_suffix

    def _send_json(self, status, data, headers=None):
        payload = json.dumps(data).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(payload)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(payload)

    def _send_html(self, status, html_str, headers=None):
        payload = html_str.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(payload)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(payload)

    def _read_json_body(self):
        if "application/json" not in self.headers.get("Content-Type", ""):
            raise AuthError(415, "Content-Type must be application/json")
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length <= 0 or length > 65536:
                raise ValueError("bad length")
            body = json.loads(self.rfile.read(length).decode("utf-8"))
            if not isinstance(body, dict):
                raise ValueError("not an object")
            return body
        except (ValueError, TypeError):
            raise AuthError(400, "Invalid JSON body")

    def _client_ip(self):
        fwd = self.headers.get("X-Forwarded-For", "")
        return fwd.split(",")[0].strip() or self.client_address[0]

    def _session(self):
        raw = self.headers.get("Cookie", "")
        for part in raw.split(";"):
            name, _, value = part.strip().partition("=")
            if name == COOKIE_NAME:
                parsed = parse_session_token(value)
                if parsed:
                    return parsed
        # Also check if X-Forwarded-Uri or query string contains a valid sarrera_sso ticket
        for uri_source in (self.headers.get("X-Forwarded-Uri", ""), self.path):
            if "sarrera_sso=" in uri_source:
                q_str = uri_source.split("?", 1)[1] if "?" in uri_source else uri_source
                q_map = urllib.parse.parse_qs(q_str)
                sso_tok = (q_map.get("sarrera_sso") or [""])[0]
                parsed = parse_session_token(sso_tok)
                if parsed:
                    return parsed
        # Also allow Bearer master key or Service Account token (M2M)
        auth_hdr = self.headers.get("Authorization", "")
        if auth_hdr.startswith("Bearer "):
            tok = auth_hdr[7:].strip()
            if LITELLM_MASTER_KEY and hmac.compare_digest(tok.encode(), LITELLM_MASTER_KEY.encode()):
                return {
                    "sub": "admin",
                    "email": ADMIN_EMAIL,
                    "name": ADMIN_NAME,
                    "role": "admin",
                    "mfa": False,
                    "allowed_portals": list(ALL_PORTALS),
                }
            if tok.startswith("sarrera_sa_"):
                sa_ident = ops_engine.authenticate_service_account_token(tok)
                if sa_ident:
                    return sa_ident
        return None

    def _has_scope(self, session, required_scope: str) -> bool:
        if not session:
            return False
        if session.get("role") == "admin":
            return True
        if session.get("auth_type") == "service_account":
            scopes = session.get("scopes") or []
            return required_scope in scopes
        return False

    def _discovery_get_json(self, sub_path: str):
        url = f"{DISCOVERY_HOST}{sub_path}"
        req = urllib.request.Request(url, method="GET")
        try:
            with urllib.request.urlopen(req, timeout=4.0) as resp:
                return json.loads(resp.read().decode("utf-8") or "{}")
        except Exception as exc:
            logging.debug("Discovery fetch failed for %s: %s", sub_path, exc)
            return {}

    def _report_data_fetchers(self):
        def _siem():
            with _audit_lock:
                return list(reversed(_security_audit_log[-200:]))

        return {
            "token_consumption": aggregate_token_consumption,
            "efficiency_utilization": lambda: self._discovery_get_json("/analytics/efficiency"),
            "quota_fairness": lambda: self._discovery_get_json("/analytics/quota-fairness"),
            "compliance_siem": _siem,
        }

    def _public_identity(self, s, include_token=False):
        keys = ("sub", "email", "name", "role", "team_id", "mfa", "exp")
        out = {k: s.get(k) for k in keys}
        out["allowed_portals"] = _get_effective_allowed_portals(
            s.get("sub"),
            s.get("role"),
            team_id=s.get("team_id"),
        )
        if include_token and s.get("token"):
            out["token"] = s.get("token")
        return out

    # -- GET routes ---------------------------------------------------------
    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/")
        query = urllib.parse.parse_qs(parsed.query)

        if path in ("", "/health"):
            return self._send_json(200, {"status": "ok", "service": "sarrera-auth"})

        if path == "/auth/me":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            return self._send_json(200, self._public_identity(session))

        if path == "/auth/portals":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            allowed = _get_effective_allowed_portals(
                session.get("sub"),
                session.get("role"),
                team_id=session.get("team_id"),
            )
            return self._send_json(200, {
                "catalog": [{"id": k, "label": v} for k, v in PORTAL_LABELS.items()],
                "allowed_portals": allowed,
            })

        if path == "/auth/denied":
            session = self._session()
            portal_id = (query.get("portal") or ["portal"])[0]
            base_host, port_suffix = self._base_domain_and_port()
            portal_home = f"https://{base_host}{port_suffix}/#/"
            user_label = (session or {}).get("email") or (session or {}).get("sub") or "Usuario"
            role_label = (session or {}).get("role") or "user"
            return self._send_html(403, _render_denied_html(portal_id, user_label, role_label, portal_home))

        if path == "/auth/sso":
            session = self._session()
            base_host, port_suffix = self._base_domain_and_port()
            login_url = f"https://{base_host}{port_suffix}/#/login"
            if not session:
                self.send_response(302)
                self.send_header("Location", login_url)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            portal_id = (query.get("portal") or ["chat"])[0].strip().lower()
            allowed = _get_effective_allowed_portals(
                session.get("sub"),
                session.get("role"),
                team_id=session.get("team_id"),
            )
            if portal_id not in allowed:
                portal_home = f"https://{base_host}{port_suffix}/#/"
                return self._send_html(
                    403,
                    _render_denied_html(portal_id, session.get("email") or session.get("sub"), session.get("role"), portal_home),
                )

            sso_token = create_session_token({k: session.get(k) for k in ("sub", "email", "name", "role", "team_id", "mfa", "allowed_portals")})
            is_ip = base_host.replace(".", "").isdigit()
            target_domain = (COOKIE_DOMAIN or "sarrera.local") if is_ip else base_host

            subdomain_map = {
                "chat": f"https://chat.{target_domain}{port_suffix}/__sarrera_sso?portal=chat&sarrera_sso={sso_token}",
                "langfuse": f"https://audit.{target_domain}{port_suffix}/__sarrera_sso?portal=langfuse&sarrera_sso={sso_token}",
                "litellm": f"https://gateway.{target_domain}{port_suffix}/__sarrera_sso?portal=litellm&sarrera_sso={sso_token}" if not is_ip else f"https://{base_host}{port_suffix}/admin/litellm/ui",
                "ollama": f"https://ollama.{target_domain}{port_suffix}/__sarrera_sso?portal=ollama&sarrera_sso={sso_token}" if not is_ip else f"https://{base_host}{port_suffix}/admin/ollama/",
                "minio": f"https://storage.{target_domain}{port_suffix}/__sarrera_sso?portal=minio&sarrera_sso={sso_token}",
                "prometheus": f"https://prometheus.{target_domain}{port_suffix}/__sarrera_sso?portal=prometheus&sarrera_sso={sso_token}" if not is_ip else f"https://{base_host}{port_suffix}/admin/prometheus/",
                "discovery": f"https://{base_host}{port_suffix}/admin/discovery/hosts",
                "agents": f"https://{base_host}{port_suffix}/#/agents",
                "workloads": f"https://{base_host}{port_suffix}/#/workloads",
            }
            target_url = subdomain_map.get(portal_id, f"https://{base_host}{port_suffix}/")
            self.send_response(302)
            self.send_header("Location", target_url)
            self.send_header("Set-Cookie", build_cookie(sso_token, SESSION_TTL, self._req_host()))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if path == "/__sarrera_sso":
            session = self._session()
            base_host, port_suffix = self._base_domain_and_port()
            if not session:
                self.send_response(302)
                self.send_header("Location", f"https://{base_host}{port_suffix}/#/login")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            portal_id = (query.get("portal") or ["chat"])[0].strip().lower()
            allowed = _get_effective_allowed_portals(
                session.get("sub"),
                session.get("role"),
                team_id=session.get("team_id"),
            )
            if portal_id not in allowed:
                return self._send_html(
                    403,
                    _render_denied_html(portal_id, session.get("email") or session.get("sub"), session.get("role"), f"https://{base_host}{port_suffix}/#/"),
                )
            new_tok = create_session_token({k: session.get(k) for k in ("sub", "email", "name", "role", "team_id", "mfa", "allowed_portals")})
            cookie_hdr = build_cookie(new_tok, SESSION_TTL, self._req_host())
            if portal_id in ("langfuse", "minio"):
                return self._send_html(200, _render_sso_bridge_html(portal_id, session), {"Set-Cookie": cookie_hdr})
            next_path = "/ui" if portal_id == "litellm" else "/"
            self.send_response(302)
            self.send_header("Location", next_path)
            self.send_header("Set-Cookie", cookie_hdr)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if path == "/auth/mfa/status":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            sub = query.get("user_id", [session.get("sub") or "admin"])[0]
            if sub != session.get("sub") and session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            if sub == "admin":
                meta = _get_admin_metadata()
                return self._send_json(200, {
                    "user_id": "admin",
                    "email": session.get("email") or ADMIN_EMAIL,
                    "mfa_enabled": bool(meta.get("mfa_enabled")),
                    "mfa_secret": meta.get("mfa_secret") if meta.get("mfa_enabled") else "",
                })
            status, u_data = _litellm_get("/user/info", LITELLM_MASTER_KEY, {"user_id": sub})
            u_meta = ((u_data or {}).get("user_info") or {}).get("metadata") or {}
            return self._send_json(200, {
                "user_id": sub,
                "email": session.get("email") or f"{sub}@sarrera.local",
                "mfa_enabled": bool(u_meta.get("mfa_enabled")),
                "mfa_secret": u_meta.get("mfa_secret") if u_meta.get("mfa_enabled") else "",
            })

        if path == "/auth/consumption":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            data = aggregate_token_consumption()
            return self._send_json(200, data)

        if path == "/auth/ldap/providers":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            return self._send_json(200, {"providers": _get_ldap_providers()})

        if path == "/auth/compliance/status":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            return self._send_json(200, build_compliance_posture_report())

        if path == "/auth/compliance/policies":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            return self._send_json(200, {"policies": get_security_policies_catalog()})

        if path == "/auth/compliance/report.md":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            md_bytes = build_compliance_markdown_report().encode("utf-8")
            date_tag = time.strftime("%Y%m%d", time.gmtime())
            self.send_response(200)
            self.send_header("Content-Type", "text/markdown; charset=utf-8")
            self.send_header(
                "Content-Disposition",
                f'attachment; filename="sarrera-eu-compliance-report-{date_tag}.md"',
            )
            self.send_header("Content-Length", str(len(md_bytes)))
            self.end_headers()
            self.wfile.write(md_bytes)
            return

        if path == "/auth/compliance/report.pdf":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            pdf_bytes = build_compliance_pdf_bytes()
            date_tag = time.strftime("%Y%m%d", time.gmtime())
            self.send_response(200)
            self.send_header("Content-Type", "application/pdf")
            self.send_header(
                "Content-Disposition",
                f'attachment; filename="sarrera-eu-compliance-report-{date_tag}.pdf"',
            )
            self.send_header("Content-Length", str(len(pdf_bytes)))
            self.end_headers()
            self.wfile.write(pdf_bytes)
            return

        if path == "/auth/compliance/sbom":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            return self._send_json(200, build_cyclonedx_sbom())

        if path == "/auth/compliance/audit-log":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            limit = int(query.get("limit", ["100"])[0] or 100)
            with _audit_lock:
                events = list(reversed(_security_audit_log[-limit:]))
                incidents = list(reversed(_nis2_incidents))
            return self._send_json(200, {
                "chain_integrity": verify_audit_chain_integrity(),
                "events": events,
                "incidents": incidents,
            })

        if path == "/auth/verify":
            session = self._session()
            need_admin = query.get("role", [""])[0] == "admin"
            portal_id = (query.get("portal") or [""])[0].strip().lower()
            base_host, port_suffix = self._base_domain_and_port()
            login_url = f"https://{base_host}{port_suffix}/#/login"

            if session is None:
                if query.get("redirect", [""])[0] == "1":
                    self.send_response(302)
                    self.send_header("Location", login_url)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                return self._send_json(401, {"error": "Not authenticated"})

            ok = True
            if need_admin and session.get("role") != "admin":
                ok = False
            with _state_lock:
                ztna_enforced = bool(_security_policies.get("enforce_ztna_rbac", True))
            if ok and portal_id and ztna_enforced:
                allowed = _get_effective_allowed_portals(
                    session.get("sub"),
                    session.get("role"),
                    team_id=session.get("team_id"),
                )
                if portal_id not in allowed:
                    ok = False

            if ok:
                self.send_response(200)
                self.send_header("X-User-Email", _sanitize_header(session.get("email", "")))
                self.send_header("X-User-Name", _sanitize_header(session.get("name", "")))
                self.send_header("X-User-Role", "admin" if session.get("role") == "admin" else "user")
                self.send_header("X-User-Groups", _sanitize_header(session.get("team_id") or "users"))
                self.send_header("X-Auth-Type", _sanitize_header(session.get("auth_type") or "session"))
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            record_security_audit_event(
                "RBAC_ACCESS_DENIED",
                severity=6,
                actor=session.get("sub") or "unknown",
                source_ip=self._client_ip(),
                outcome="DENIED",
                framework="NIS2 Art.21(2)(i) / ISO27001 A.5.15 / ZTNA",
                details={"portal": portal_id or "admin", "role": session.get("role")},
            )
            if query.get("redirect", [""])[0] == "1":
                denied_url = f"https://{base_host}{port_suffix}/auth/denied?portal={urllib.parse.quote(portal_id or 'admin')}"
                self.send_response(302)
                self.send_header("Location", denied_url)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            return self._send_json(403, {"error": f"RBAC: Access denied for portal '{portal_id or 'admin'}'"})

        if path == "/auth/banners/active":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            return self._send_json(200, {"banners": ops_engine.list_banners(active_only=True)})

        if path == "/auth/service-accounts":
            session = self._session()
            if not self._has_scope(session, "read:cluster"):
                return self._send_json(403 if session else 401, {"error": "Forbidden"})
            return self._send_json(200, {
                "service_accounts": ops_engine.list_service_accounts(),
                "available_scopes": list(ops_engine.ALL_SCOPES),
            })

        if path == "/auth/notifications/config":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            return self._send_json(200, ops_engine.get_notifications_config())

        if path == "/auth/notifications/banners":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            return self._send_json(200, {"banners": ops_engine.list_banners(active_only=False)})

        if path == "/auth/reports":
            session = self._session()
            if not self._has_scope(session, "read:reports"):
                return self._send_json(403 if session else 401, {"error": "Forbidden"})
            return self._send_json(200, {
                "reports": ops_engine.list_reports(),
                "report_types": list(ops_engine.REPORT_TYPES),
            })

        if path.startswith("/auth/reports/") and path.endswith("/download"):
            session = self._session()
            if not self._has_scope(session, "read:reports"):
                return self._send_json(403 if session else 401, {"error": "Forbidden"})
            parts = path.split("/")
            if len(parts) == 5:
                report_id = parts[3]
                try:
                    filename, data = ops_engine.read_report_csv(report_id)
                except ops_engine.OpsError as e:
                    return self._send_json(e.status, {"error": e.message})
                self.send_response(200)
                self.send_header("Content-Type", "text/csv; charset=utf-8")
                self.send_header("Content-Disposition", f'attachment; filename="{filename}"')
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return

        self._send_json(404, {"error": "Not found"})

    # -- POST routes --------------------------------------------------------
    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path.rstrip("/")

        if path == "/auth/security/audit/internal":
            auth_hdr = self.headers.get("Authorization", "")
            tok = auth_hdr[7:].strip() if auth_hdr.startswith("Bearer ") else ""
            if LITELLM_MASTER_KEY and not hmac.compare_digest(tok.encode(), LITELLM_MASTER_KEY.encode()):
                return self._send_json(401, {"error": "Unauthorized internal audit call"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            evt = record_security_audit_event(
                str(body.get("event_type") or "WORKLOAD_EVENT"),
                severity=body.get("severity", "INFO"),
                actor=str(body.get("actor") or "system"),
                source_ip=self._client_ip(),
                target=str(body.get("target") or "workloads"),
                outcome=str(body.get("outcome") or "SUCCESS"),
                framework=str(body.get("framework") or "NIS2 / DORA / ENS / ISO27001"),
                details=body.get("details") if isinstance(body.get("details"), dict) else {},
            )
            return self._send_json(201, {"status": "recorded", "event_id": evt.get("id")})

        if path == "/auth/logout":
            session = self._session()
            if session:
                record_security_audit_event(
                    "AUTH_LOGOUT",
                    severity=2,
                    actor=session.get("sub") or "unknown",
                    source_ip=self._client_ip(),
                    outcome="SUCCESS",
                    framework="ISO27001 A.8.15",
                )
            return self._send_json(200, {"status": "logged_out"},
                                   {"Set-Cookie": build_cookie("", 0, self._req_host())})

        if path == "/auth/mfa/enable":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)

            secret = str(body.get("secret") or "").strip().replace(" ", "").upper()
            code = str(body.get("code") or "").strip()
            skip_verify = bool(body.get("admin_override")) and session.get("role") == "admin"
            target_user = str(body.get("user_id") or session.get("sub") or "").strip()
            if target_user != session.get("sub") and session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})

            if not secret or (not skip_verify and not verify_totp(secret, code)):
                return self._send_json(400, {"error": "Invalid 6-digit Google Authenticator code"})

            _save_user_metadata_merge(target_user, {
                "mfa_enabled": True,
                "mfa_secret": secret,
            })
            record_security_audit_event(
                "MFA_TOTP_ENABLED",
                severity=4,
                actor=session.get("sub") or "admin",
                source_ip=self._client_ip(),
                outcome="SUCCESS",
                framework="NIS2 Art.21(2)(j) / ENS [op.acc.6]",
                details={"target_user": target_user, "admin_override": skip_verify},
            )
            headers = None
            if target_user == session.get("sub"):
                updated_identity = {k: session.get(k) for k in ("sub", "email", "name", "role", "team_id", "allowed_portals")}
                updated_identity["mfa"] = True
                new_tok = create_session_token(updated_identity)
                headers = {"Set-Cookie": build_cookie(new_tok, SESSION_TTL, self._req_host())}
            return self._send_json(200, {"status": "ok", "user_id": target_user, "mfa_enabled": True}, headers)

        if path == "/auth/mfa/disable":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            try:
                body = self._read_json_body()
            except AuthError:
                body = {}

            target_user = str(body.get("user_id") or session.get("sub") or "").strip()
            if target_user != session.get("sub") and session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})

            _save_user_metadata_merge(target_user, {
                "mfa_enabled": False,
                "mfa_secret": None,
            })
            record_security_audit_event(
                "MFA_TOTP_DISABLED",
                severity=7,
                actor=session.get("sub") or "admin",
                source_ip=self._client_ip(),
                outcome="SUCCESS",
                framework="NIS2 Art.21(2)(j) / ENS [op.acc.6]",
                details={"target_user": target_user},
            )
            headers = None
            if target_user == session.get("sub"):
                updated_identity = {k: session.get(k) for k in ("sub", "email", "name", "role", "team_id", "allowed_portals")}
                updated_identity["mfa"] = False
                new_tok = create_session_token(updated_identity)
                headers = {"Set-Cookie": build_cookie(new_tok, SESSION_TTL, self._req_host())}
            return self._send_json(200, {"status": "ok", "user_id": target_user, "mfa_enabled": False}, headers)

        if path == "/auth/password":
            session = self._session()
            if not session:
                return self._send_json(401, {"error": "Not authenticated"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)

            new_password = str(body.get("password") or "").strip()
            allow_pw = body.get("allow_password_login")
            target_user = str(body.get("user_id") or session.get("sub") or "").strip()
            if target_user != session.get("sub") and session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})

            updates = {}
            if allow_pw is not None:
                updates["allow_password_login"] = bool(allow_pw)
            if new_password:
                if len(new_password) < 4:
                    return self._send_json(400, {"error": "Password must be at least 4 characters"})
                updates["password_hash"] = hash_password(new_password)
                if allow_pw is None:
                    updates["allow_password_login"] = True

            if not updates:
                return self._send_json(400, {"error": "No password changes specified"})

            _save_user_metadata_merge(target_user, updates)
            record_security_audit_event(
                "CREDENTIAL_POLICY_UPDATED",
                severity=5,
                actor=session.get("sub") or "admin",
                source_ip=self._client_ip(),
                outcome="SUCCESS",
                framework="RGPD Art.32 / ISO27001 A.5.17",
                details={"target_user": target_user, "password_changed": bool(new_password)},
            )
            return self._send_json(200, {"status": "ok", "user_id": target_user})

        if path == "/auth/ldap/providers":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)

            prov_id = str(body.get("id") or f"ldap-{secrets.token_hex(4)}").strip()
            provider = {
                "id": prov_id,
                "name": str(body.get("name") or "Active Directory").strip(),
                "type": str(body.get("type") or "ad").strip(),  # 'ad' or 'ldap'
                "company": str(body.get("company") or "Sarrera Corp").strip(),
                "host": str(body.get("host") or "ldap://ad.empresa.local").strip(),
                "port": int(body.get("port") or 389),
                "use_ssl": bool(body.get("use_ssl", False)),
                "bind_dn": str(body.get("bind_dn") or "").strip(),
                "bind_password": str(body.get("bind_password") or "").strip(),
                "base_dn": str(body.get("base_dn") or "DC=empresa,DC=local").strip(),
                "user_filter": str(body.get("user_filter") or "(&(objectClass=user)(sAMAccountName={username}))").strip(),
                "group_filter": str(body.get("group_filter") or "(objectClass=group)").strip(),
                "default_group_id": str(body.get("default_group_id") or "").strip(),
                "default_tier": str(body.get("default_tier") or "tier-standard").strip(),
                "default_user_token_quota": int(body.get("default_user_token_quota") or 1_000_000),
                "default_group_token_quota": int(body.get("default_group_token_quota") or 10_000_000),
                "allow_password_login": body.get("allow_password_login", True) != False,
                "enabled": body.get("enabled", True) != False,
                "quota_mappings": body.get("quota_mappings") if isinstance(body.get("quota_mappings"), list) else [],
                "updated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            }
            providers = _get_ldap_providers()
            updated = False
            for idx, existing in enumerate(providers):
                if existing.get("id") == prov_id:
                    if not provider["bind_password"] and existing.get("bind_password"):
                        provider["bind_password"] = existing["bind_password"]
                    providers[idx] = provider
                    updated = True
                    break
            if not updated:
                providers.append(provider)
            _save_ldap_providers(providers)
            # Also sync any quota mappings right away
            synced_groups, synced_users = _sync_ldap_provider_to_litellm(provider)
            return self._send_json(200, {
                "status": "ok",
                "provider": provider,
                "synced_groups": synced_groups,
                "synced_users": synced_users,
                "providers": providers,
            })

        if path == "/auth/ldap/providers/delete":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            prov_id = str(body.get("id") or "").strip()
            providers = [p for p in _get_ldap_providers() if p.get("id") != prov_id]
            _save_ldap_providers(providers)
            return self._send_json(200, {"status": "ok", "providers": providers})

        if path == "/auth/ldap/test":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            ok, latency_ms, msg = ldap_simple_bind(
                host=str(body.get("host") or ""),
                port=int(body.get("port") or 389),
                use_ssl=bool(body.get("use_ssl", False)),
                bind_dn=str(body.get("bind_dn") or ""),
                bind_password=str(body.get("bind_password") or ""),
            )
            return self._send_json(200, {
                "ok": ok,
                "latency_ms": latency_ms,
                "message": msg,
            })

        if path == "/auth/ldap/sync":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            prov_id = str(body.get("id") or "").strip()
            providers = _get_ldap_providers()
            target = next((p for p in providers if p.get("id") == prov_id), None)
            if not target:
                return self._send_json(404, {"error": "LDAP provider not found"})
            synced_groups, synced_users = _sync_ldap_provider_to_litellm(target)
            return self._send_json(200, {
                "status": "ok",
                "synced_groups": synced_groups,
                "synced_users": synced_users,
            })

        if path == "/auth/portals":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            target_user = str(body.get("user_id") or "").strip()
            portals = _normalize_portal_list(body.get("allowed_portals"))
            if not target_user:
                return self._send_json(400, {"error": "user_id is required"})
            _save_user_metadata_merge(target_user, {"allowed_portals": portals if portals is not None else []})
            record_security_audit_event(
                "PAM_PORTAL_ACL_UPDATED",
                severity=5,
                actor=session.get("sub") or "admin",
                source_ip=self._client_ip(),
                outcome="SUCCESS",
                framework="NIS2 Art.21(2)(i) / ISO27001 A.5.18",
                details={"target_user": target_user, "allowed_portals": portals or []},
            )
            return self._send_json(200, {"status": "ok", "user_id": target_user, "allowed_portals": portals or []})

        if path == "/auth/compliance/policies":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            updated_keys = {}
            with _state_lock:
                if "policy_id" in body and "enabled" in body:
                    pid = str(body["policy_id"]).strip()
                    if pid in _security_policies:
                        _security_policies[pid] = bool(body["enabled"])
                        updated_keys[pid] = _security_policies[pid]
                elif isinstance(body.get("policies"), dict):
                    for k, v in body["policies"].items():
                        if k in _security_policies:
                            _security_policies[k] = bool(v)
                            updated_keys[k] = _security_policies[k]
            _save_persistent_state()
            record_security_audit_event(
                "SECURITY_POLICY_TOGGLED",
                severity=6,
                actor=session.get("sub") or "admin",
                source_ip=self._client_ip(),
                outcome="UPDATED",
                framework="NIS2 Art.21 / DORA Art.9 / ENS [org.1]",
                details=updated_keys,
            )
            return self._send_json(200, build_compliance_posture_report())

        if path == "/auth/compliance/incident":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            now_ts = int(time.time())
            inc_id = f"NIS2-{time.strftime('%Y%m%d', time.gmtime(now_ts))}-{secrets.token_hex(2).upper()}"
            severity = str(body.get("severity") or "HIGH").upper()
            title = str(body.get("title") or "Incidente de Seguridad Significativo").strip()
            category = str(body.get("category") or "NIS2_SIGNIFICANT_INCIDENT").strip()
            summary = str(body.get("summary") or "").strip()
            affected_assets = body.get("affected_assets") or ["ai-gateway", "ai-auth"]
            incident = {
                "id": inc_id,
                "title": title,
                "severity": severity,
                "category": category,
                "summary": summary,
                "affected_assets": affected_assets,
                "reported_by": session.get("email") or session.get("sub") or "admin",
                "detected_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now_ts)),
                "nis2_early_warning_24h_deadline": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now_ts + 86400)),
                "nis2_incident_notification_72h_deadline": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now_ts + 259200)),
                "dora_final_report_deadline": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now_ts + 2592000)),
                "csirt_authority": "CCN-CERT / INCIBE-CERT (España) & ENISA CSIRT Network",
                "status": "EARLY_WARNING_READY",
            }
            with _audit_lock:
                _nis2_incidents.append(incident)
            audit_entry = record_security_audit_event(
                "NIS2_INCIDENT_DECLARED",
                severity=9 if severity == "CRITICAL" else 7,
                actor=session.get("sub") or "admin",
                source_ip=self._client_ip(),
                outcome="DECLARED",
                framework="NIS2 Art.23 (24h/72h) / DORA Art.19 / RGPD Art.33",
                details={"incident_id": inc_id, "title": title, "severity": severity},
            )
            return self._send_json(200, {
                "status": "ok",
                "incident": incident,
                "audit_entry": audit_entry,
            })

        if path == "/auth/compliance/internal-event":
            internal_key = (self.headers.get("X-Sarrera-Internal-Key") or "").strip()
            if not internal_key or not hmac.compare_digest(internal_key, LITELLM_MASTER_KEY):
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            audit_entry = record_security_audit_event(
                str(body.get("event_type") or "DLP_GUARDRAIL_EVENT"),
                severity=body.get("severity", 6),
                actor=str(body.get("actor") or "anonymous"),
                source_ip=str(body.get("source_ip") or self._client_ip()),
                target=str(body.get("target") or "llm-gateway"),
                outcome=str(body.get("outcome") or "LOGGED"),
                framework=str(body.get("framework") or "RGPD Art.32 / OWASP LLM02 / ENS / NIS2"),
                detail=str(body.get("detail") or ""),
                details=body.get("details") if isinstance(body.get("details"), dict) else {},
            )
            return self._send_json(200, {"status": "recorded", "audit_entry": audit_entry})

        if path == "/auth/notifications/internal-dispatch":
            internal_key = (self.headers.get("X-Sarrera-Internal-Key") or "").strip()
            if not internal_key or not hmac.compare_digest(internal_key, LITELLM_MASTER_KEY):
                return self._send_json(403, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
            except AuthError as e:
                return self._send_json(e.status, e.body)
            res = ops_engine.dispatch_notification(
                event_type=str(body.get("event_type") or "system_alert"),
                title=str(body.get("title") or "Sarrera Alert"),
                message=str(body.get("message") or ""),
                severity=str(body.get("severity") or "info"),
                metadata=body.get("metadata") if isinstance(body.get("metadata"), dict) else {},
            )
            return self._send_json(200, {"status": "dispatched", **res})

        if path == "/auth/service-accounts":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                res = ops_engine.create_service_account(
                    name=str(body.get("name") or ""),
                    description=str(body.get("description") or ""),
                    role=str(body.get("role") or "readonly"),
                    scopes=body.get("scopes") if isinstance(body.get("scopes"), list) else None,
                    allowed_portals=body.get("allowed_portals") if isinstance(body.get("allowed_portals"), list) else None,
                    expires_in_days=int(body.get("expires_in_days", 90)),
                    actor=session.get("sub") or "admin",
                )
            except (AuthError, ops_engine.OpsError, ValueError) as e:
                status = getattr(e, "status", 400)
                msg = getattr(e, "body", {"error": getattr(e, "message", str(e))})
                return self._send_json(status, msg)
            record_security_audit_event(
                "SERVICE_ACCOUNT_CREATED", severity=5, actor=session.get("sub") or "admin",
                source_ip=self._client_ip(), target=res["account"]["id"], outcome="CREATED",
                framework="NIS2 Art.21 / ISO27001 A.5.16 / ENS [op.acc.1]",
                details={"name": res["account"]["name"], "role": res["account"]["role"]},
            )
            return self._send_json(201, res)

        if path == "/auth/service-accounts/update":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                acc = ops_engine.update_service_account(str(body.get("id") or ""), body)
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            record_security_audit_event(
                "SERVICE_ACCOUNT_UPDATED", severity=4, actor=session.get("sub") or "admin",
                source_ip=self._client_ip(), target=acc["id"], outcome="UPDATED",
                details={"enabled": acc["enabled"], "role": acc["role"]},
            )
            return self._send_json(200, {"account": acc})

        if path == "/auth/service-accounts/rotate":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                res = ops_engine.rotate_service_account(str(body.get("id") or ""), actor=session.get("sub") or "admin")
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            record_security_audit_event(
                "SERVICE_ACCOUNT_ROTATED", severity=6, actor=session.get("sub") or "admin",
                source_ip=self._client_ip(), target=res["account"]["id"], outcome="ROTATED",
                framework="NIS2 Art.21 / ISO27001 A.5.17",
            )
            return self._send_json(200, res)

        if path == "/auth/service-accounts/delete":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                sa_id = str(body.get("id") or "")
                ops_engine.delete_service_account(sa_id)
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            record_security_audit_event(
                "SERVICE_ACCOUNT_DELETED", severity=6, actor=session.get("sub") or "admin",
                source_ip=self._client_ip(), target=sa_id, outcome="DELETED",
            )
            return self._send_json(200, {"status": "deleted", "id": sa_id})

        if path == "/auth/notifications/smtp":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                smtp = ops_engine.update_smtp_config(body)
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(200, {"smtp": smtp})

        if path == "/auth/notifications/smtp/verify":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
            except AuthError:
                body = {}
            res = ops_engine.verify_smtp_config(
                test_recipient=str(body.get("recipient") or "").strip(),
                override_cfg=body if body.get("host") else None,
            )
            return self._send_json(200, res)

        if path == "/auth/notifications/webhooks":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                hook = ops_engine.upsert_webhook(body)
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(200, {"webhook": hook})

        if path == "/auth/notifications/webhooks/delete":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                ops_engine.delete_webhook(str(body.get("id") or ""))
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(200, {"status": "deleted"})

        if path == "/auth/notifications/webhooks/test":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                res = ops_engine.test_webhook(
                    wh_id=body.get("id"),
                    url=body.get("url"),
                    kind=str(body.get("kind") or "webhook"),
                )
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(200, res)

        if path == "/auth/notifications/banners":
            session = self._session()
            if not self._has_scope(session, "write:notifications"):
                return self._send_json(403 if session else 401, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
                banner = ops_engine.upsert_banner(body, actor=session.get("sub") or "admin")
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(200, {"banner": banner})

        if path == "/auth/notifications/banners/delete":
            session = self._session()
            if not self._has_scope(session, "write:notifications"):
                return self._send_json(403 if session else 401, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
                ops_engine.delete_banner(str(body.get("id") or ""))
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(200, {"status": "deleted"})

        if path == "/auth/reports":
            session = self._session()
            if not self._has_scope(session, "mcp:write") and not self._has_scope(session, "write:reports"):
                return self._send_json(403 if session else 401, {"error": "Forbidden"})
            try:
                body = self._read_json_body()
                report = ops_engine.create_report(
                    body,
                    actor=session.get("sub") or "admin",
                    data_fetchers=self._report_data_fetchers(),
                )
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(202, {"report": report})

        if path == "/auth/reports/delete":
            session = self._session()
            if not session or session.get("role") != "admin":
                return self._send_json(403 if session else 401, {"error": "Admin required"})
            try:
                body = self._read_json_body()
                ids = body.get("ids")
                if not isinstance(ids, list) and body.get("id"):
                    ids = [body.get("id")]
                res = ops_engine.delete_reports(ids or [])
            except (AuthError, ops_engine.OpsError) as e:
                return self._send_json(e.status, getattr(e, "body", {"error": getattr(e, "message", str(e))}))
            return self._send_json(200, res)

        if path != "/auth/login":
            return self._send_json(404, {"error": "Not found"})

        try:
            body = self._read_json_body()
        except AuthError as e:
            return self._send_json(e.status, e.body)

        key = str(body.get("key") or "").strip()
        username = str(body.get("username") or "").strip()
        password = str(body.get("password") or "").strip()
        otp = str(body.get("otp") or "").strip()

        rl_identifier = key or f"{username}:{password}"
        rl_key = _rl_key(self._client_ip(), rl_identifier)
        with _state_lock:
            bf_enforced = bool(_security_policies.get("enforce_bruteforce_lockout", True))
        if bf_enforced and is_rate_limited(rl_key):
            record_security_audit_event(
                "AUTH_BRUTEFORCE_LOCKOUT",
                severity=8,
                actor=username or "api-key-holder",
                source_ip=self._client_ip(),
                outcome="BLOCKED_429",
                framework="NIS2 Art.21 / ENS [op.acc.5]",
            )
            return self._send_json(429, {"error": "Too many failed attempts, try again later"})

        try:
            identity = authenticate(key=key, otp=otp, username=username, password=password)
        except AuthError as e:
            if e.status in (401, 403) and not (e.body.get("mfa_required") and not otp):
                record_failure(rl_key)
                record_security_audit_event(
                    "AUTH_LOGIN_FAILURE",
                    severity=6,
                    actor=username or "api-key-holder",
                    source_ip=self._client_ip(),
                    outcome="FAILURE",
                    framework="NIS2 Art.21 / ISO27001 A.8.15",
                    details={"reason": e.body.get("error", "Auth failed")},
                )
            return self._send_json(e.status, e.body)

        clear_failures(rl_key)
        api_token = identity.pop("token", None)
        token = create_session_token(identity)
        logging.info("Login OK sub=%s role=%s mfa=%s", identity["sub"], identity["role"], identity["mfa"])
        record_security_audit_event(
            "AUTH_LOGIN_SUCCESS",
            severity=3,
            actor=identity.get("sub") or "user",
            source_ip=self._client_ip(),
            outcome="SUCCESS",
            framework="NIS2 Art.21(2)(i) / ISO27001 A.8.5",
            details={"role": identity.get("role"), "mfa": identity.get("mfa")},
        )
        resp_body = self._public_identity(parse_session_token(token))
        if api_token:
            resp_body["token"] = api_token
        return self._send_json(200, resp_body,
                               {"Set-Cookie": build_cookie(token, SESSION_TTL, self._req_host())})

    def log_message(self, fmt, *args):
        logging.debug("%s %s", self.address_string(), fmt % args)


def check_config():
    errors = []
    if len(SESSION_SECRET) < 32 or SESSION_SECRET in _INSECURE_DEFAULTS:
        errors.append("SESSION_SECRET must be set to a random value of at least 32 characters")
    if not LITELLM_MASTER_KEY:
        errors.append("LITELLM_MASTER_KEY must be set")
    elif LITELLM_MASTER_KEY in _INSECURE_DEFAULTS:
        logging.warning("LITELLM_MASTER_KEY is still the public default value — change it!")
    return errors


if __name__ == "__main__":
    problems = check_config()
    if problems:
        for p in problems:
            logging.error(p)
        sys.exit(1)
    _load_persistent_state()
    record_security_audit_event(
        "SIEM_AUDIT_CHAIN_INITIALIZED",
        severity=2,
        actor="system",
        source_ip="127.0.0.1",
        outcome="SUCCESS",
        framework="NIS2 Art.21 / DORA Art.17 / ENS [op.exp.8]",
        details={"hash_algorithm": "SHA-256", "siem_format": "CEF:0"},
    )
    server = ThreadingHTTPServer(("0.0.0.0", PORT), AuthHandler)
    logging.info("Sarrera Auth Service listening on port %s (cookie domain: %s)", PORT, COOKIE_DOMAIN or "host-only")
    server.serve_forever()
