"""
Sarrera Guardrails & DLP Engine (v1.9.0)
========================================
Modular, zero-dependency Data Loss Prevention (DLP) & Prompt Security engine
incorporating Cloudflare DLP Predefined Profiles, Cloudflare AI Gateway
Guardrails (Llama Guard S1-S14 + Prompt Guard P1), OWASP LLM Top 10 (2025),
and Spanish/EU RGPD/ENS/PCI-DSS/DORA validators.

Designed as an isolated module inside `services/discovery` so it runs in-process
with sub-millisecond latency today, and can be lifted verbatim into a dedicated
`services/guardrails` container if heavy ML/NLP dependencies (e.g., Presidio,
LLM Guard, ONNX) are added later.

Policy Precedence Hierarchy:
  1. If `global_policy.enabled` is True:
       -> Enforce ONLY `global_policy`. User and Group policies are ignored.
  2. If `global_policy.enabled` is False:
       a. If the resolved user has an enabled policy in `user_policies`:
            -> Enforce the User policy.
       b. Else if any of the user's groups has an enabled policy in `group_policies`:
            -> Enforce the Group policy (merging multiple active groups by
               most-restrictive action: block > redact > audit).
       c. Else:
            -> Pass-through (no filtering).
"""

import copy
import json
import os
import re
import secrets
import threading
import time
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

# ==============================================================================
# PERSISTENCE & RUNTIME STATE
# ==============================================================================
_DEFAULT_DATA_DIR = "/data" if os.path.isdir("/data") and os.access("/data", os.W_OK) else "/tmp"
GUARDRAILS_CONFIG_FILE = os.environ.get(
    "GUARDRAILS_CONFIG_FILE",
    os.path.join(_DEFAULT_DATA_DIR, "sarrera_guardrails_config.json"),
)
EXTERNAL_GUARDRAILS_URL = os.environ.get("GUARDRAILS_URL", "").strip()

_CONFIG_LOCK = threading.RLock()
_STATS_LOCK = threading.Lock()

GUARDRAILS_HISTORY: List[Dict[str, Any]] = []  # Ring buffer (last 100 events)
GUARDRAILS_COUNTERS: Dict[str, Any] = {
    "total_evaluated": 0,
    "allowed": 0,
    "blocked": 0,
    "redacted": 0,
    "audited": 0,
    "bypassed_no_policy": 0,
    "by_rule": {},
    "by_category": {},
    "by_scope": {"global": 0, "user": 0, "group": 0, "none": 0},
}

ACTION_SEVERITY = {
    "allow": 0,
    "audit": 1,
    "redact": 2,
    "block": 3,
}

# ==============================================================================
# BUILT-IN RULE CATALOG (23 Detectors — Spain/EU + Cloudflare DLP & AI Gateway)
# ==============================================================================
RULE_CATALOG: List[Dict[str, Any]] = [
    # --- 1. PII ESPAÑA / UE (Cloudflare DLP National Identifiers & RGPD) ---
    {
        "id": "es_dni_nie",
        "name": "DNI / NIF / NIE Español",
        "category": "pii",
        "category_label": "Datos Personales — PII (Cloudflare National IDs / RGPD)",
        "source": "Cloudflare DLP · España",
        "description": "Detecta DNI/NIF y NIE españoles con validación real de letra de control (módulo 23) para evitar falsos positivos en código.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["RGPD Art.32", "LOPDGDD", "ENS", "Cloudflare DLP"],
    },
    {
        "id": "es_cif",
        "name": "CIF / NIF Empresas (España)",
        "category": "pii",
        "category_label": "Datos Personales — PII (Cloudflare National IDs / RGPD)",
        "source": "Cloudflare DLP · España",
        "description": "Detecta CIF españoles de entidades jurídicas con validación real de dígito/letra de control.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["RGPD Art.32", "LOPDGDD", "Cloudflare DLP"],
    },
    {
        "id": "es_nss",
        "name": "Número Seguridad Social (NSS España)",
        "category": "pii",
        "category_label": "Datos Personales — PII (Cloudflare National IDs / RGPD)",
        "source": "Cloudflare DLP · España",
        "description": "Detecta números de afiliación a la Seguridad Social española (12 dígitos, código de provincia 01-53 y control módulo 97).",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["RGPD Art.9", "RGPD Art.32", "ENS"],
    },
    {
        "id": "cf_eu_us_national_id",
        "name": "Identificadores Internacionales (US SSN, Pasaporte ES/UE)",
        "category": "pii",
        "category_label": "Datos Personales — PII (Cloudflare National IDs / RGPD)",
        "source": "Cloudflare DLP Predefined",
        "description": "Perfil Cloudflare National IDs: detecta Social Security Number (US SSN XXX-XX-XXXX) y pasaportes europeos/españoles con contexto.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["Cloudflare DLP", "RGPD Art.32", "CCPA"],
    },
    {
        "id": "pii_email",
        "name": "Correos Electrónicos (Emails)",
        "category": "pii",
        "category_label": "Datos Personales — PII (Cloudflare National IDs / RGPD)",
        "source": "Cloudflare DLP · PII",
        "description": "Detecta direcciones de correo electrónico (respeta la lista Allowlist, p. ej. @example.com).",
        "default_enabled": False,
        "supports_redact": True,
        "compliance": ["RGPD Art.32", "Cloudflare DLP"],
    },
    {
        "id": "pii_phone",
        "name": "Teléfonos (España e Internacional E.164)",
        "category": "pii",
        "category_label": "Datos Personales — PII (Cloudflare National IDs / RGPD)",
        "source": "Cloudflare DLP · PII",
        "description": "Detecta números de teléfono españoles (+34, móviles 6xx/7xx, fijos 8xx/9xx) e internacionales E.164.",
        "default_enabled": False,
        "supports_redact": True,
        "compliance": ["RGPD Art.32", "Cloudflare DLP"],
    },
    {
        "id": "cf_health_phi",
        "name": "Datos de Salud / Historias Clínicas (HIPAA / RGPD Art. 9)",
        "category": "pii",
        "category_label": "Datos Personales — PII (Cloudflare National IDs / RGPD)",
        "source": "Cloudflare DLP Health",
        "description": "Perfil Cloudflare Health: detecta identificadores sanitarios (CIP/SNS, nº historia clínica), códigos ICD-10 y diagnósticos médicos con contexto.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["RGPD Art.9", "HIPAA", "Cloudflare DLP"],
    },
    # --- 2. DATOS FINANCIEROS (Cloudflare Financial Information / PCI-DSS / DORA) ---
    {
        "id": "fin_iban",
        "name": "IBAN / Cuentas Bancarias SEPA",
        "category": "financial",
        "category_label": "Financiero (Cloudflare Financial / PCI-DSS / DORA)",
        "source": "Cloudflare DLP Financial",
        "description": "Detecta códigos IBAN españoles (ESxx) y europeos con validación real ISO 7064 (MOD-97).",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["PCI-DSS", "DORA", "RGPD Art.32", "Cloudflare DLP"],
    },
    {
        "id": "fin_credit_card",
        "name": "Tarjetas Bancarias (Visa / Mastercard / Amex / Discover)",
        "category": "financial",
        "category_label": "Financiero (Cloudflare Financial / PCI-DSS / DORA)",
        "source": "Cloudflare DLP Financial",
        "description": "Detecta números de tarjeta de crédito o débito verificados matemáticamente mediante el algoritmo de Luhn.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["PCI-DSS", "DORA", "Cloudflare DLP"],
    },
    {
        "id": "cf_swift_bic",
        "name": "Códigos SWIFT / BIC y Routing Bancario",
        "category": "financial",
        "category_label": "Financiero (Cloudflare Financial / PCI-DSS / DORA)",
        "source": "Cloudflare DLP Financial",
        "description": "Detecta códigos bancarios SWIFT/BIC con contexto financiero (BBVAESMM, CAIXESBB, BSCHESMM, etc.) y ABA routing.",
        "default_enabled": False,
        "supports_redact": True,
        "compliance": ["DORA", "PCI-DSS", "Cloudflare DLP"],
    },
    # --- 3. SECRETOS DE CÓDIGO Y CREDENCIALES (Cloudflare Credentials & Secrets / OWASP LLM02) ---
    {
        "id": "secret_cloud_api_keys",
        "name": "API Keys Cloud y Tokens (AWS / Azure / GCP / Cloudflare / GitHub / Stripe)",
        "category": "secrets",
        "category_label": "Secretos y Credenciales (Cloudflare Secrets / OWASP LLM02)",
        "source": "Cloudflare DLP Secrets",
        "description": "Detecta claves AWS (AKIA/ASIA), Azure SAS/Storage, GCP (AIza), Cloudflare API tokens, GitHub (ghp_/github_pat_), GitLab, Slack, Stripe, OpenAI/Anthropic (sk-) y asignaciones de secretos.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["OWASP LLM02", "Cloudflare DLP", "ISO 27001", "NIS2"],
    },
    {
        "id": "secret_private_keys",
        "name": "Claves Privadas Criptográficas (PEM / SSH / PGP)",
        "category": "secrets",
        "category_label": "Secretos y Credenciales (Cloudflare Secrets / OWASP LLM02)",
        "source": "Cloudflare DLP Secrets",
        "description": "Detecta bloques de claves privadas RSA, EC, DSA, OpenSSH o PGP (-----BEGIN ... PRIVATE KEY-----).",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["OWASP LLM02", "Cloudflare DLP", "ENS", "NIS2"],
    },
    {
        "id": "secret_jwt_bearer",
        "name": "Tokens JWT y Credenciales Bearer",
        "category": "secrets",
        "category_label": "Secretos y Credenciales (Cloudflare Secrets / OWASP LLM02)",
        "source": "Cloudflare DLP Secrets",
        "description": "Detecta tokens JSON Web Token (eyJ...) y cabeceras Authorization: Bearer hardcodeadas.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["OWASP LLM02", "Cloudflare DLP", "ISO 27001"],
    },
    {
        "id": "secret_db_uri",
        "name": "Cadenas de Conexión a BD con Contraseña",
        "category": "secrets",
        "category_label": "Secretos y Credenciales (Cloudflare Secrets / OWASP LLM02)",
        "source": "Cloudflare DLP Secrets",
        "description": "Detecta URIs de PostgreSQL, MySQL, MongoDB, Redis, MSSQL, JDBC o AMQP con usuario y contraseña embebidos.",
        "default_enabled": True,
        "supports_redact": True,
        "compliance": ["OWASP LLM02", "Cloudflare DLP", "ENS", "NIS2"],
    },
    # --- 4. INFRAESTRUCTURA Y PROPIEDAD INTELECTUAL (Cloudflare S8 & Source Code) ---
    {
        "id": "infra_private_ip",
        "name": "IPs Privadas y Dominios Internos Corporativos",
        "category": "corporate",
        "category_label": "Infraestructura y Propiedad Intelectual (Cloudflare S8)",
        "source": "Sarrera Enterprise",
        "description": "Detecta direcciones IPv4 privadas (10.x, 172.16-31.x, 192.168.x) y hosts internos (.corp, .internal, .intra). Respeta Allowlist.",
        "default_enabled": False,
        "supports_redact": True,
        "compliance": ["NIS2", "ENS"],
    },
    {
        "id": "corp_confidential_markers",
        "name": "Marcas de Confidencialidad Interna",
        "category": "corporate",
        "category_label": "Infraestructura y Propiedad Intelectual (Cloudflare S8)",
        "source": "Cloudflare DLP · S8",
        "description": "Detecta documentos etiquetados como CONFIDENTIAL, CONFIDENCIAL, INTERNAL USE ONLY, PROPRIETARY o RESTRICTED.",
        "default_enabled": True,
        "supports_redact": False,
        "compliance": ["ISO 27001", "DORA", "Cloudflare S8"],
    },
    {
        "id": "corp_sql_dump",
        "name": "Volcados SQL de Datos Reales",
        "category": "corporate",
        "category_label": "Infraestructura y Propiedad Intelectual (Cloudflare S8)",
        "source": "Sarrera Enterprise",
        "description": "Detecta sentencias INSERT INTO ... VALUES sobre tablas sensibles (users, clientes, usuarios, empleados, pagos, nominas, pacientes).",
        "default_enabled": True,
        "supports_redact": False,
        "compliance": ["RGPD Art.32", "OWASP LLM02"],
    },
    {
        "id": "cf_s8_intellectual_property",
        "name": "[Cloudflare S8] Propiedad Intelectual y Evasión de Licencias/DRM",
        "category": "corporate",
        "category_label": "Infraestructura y Propiedad Intelectual (Cloudflare S8)",
        "source": "Cloudflare AI Guardrails S8",
        "description": "Taxonomía Cloudflare S8: detecta solicitudes para crackear licencias, eludir DRM o exfiltrar algoritmos/código marcado como propietario.",
        "default_enabled": False,
        "supports_redact": False,
        "compliance": ["Cloudflare S8", "ISO 27001"],
    },
    # --- 5. CLOUDFLARE AI GATEWAY GUARDRAILS (P1 + Llama Guard S1-S14 / OWASP) ---
    {
        "id": "sec_prompt_injection",
        "name": "[Cloudflare P1] Prompt Injection, Jailbreak y Extracción System Prompt",
        "category": "llm_security",
        "category_label": "Cloudflare AI Guardrails (P1 / S1–S14 / OWASP)",
        "source": "Cloudflare Prompt Guard P1",
        "description": "Taxonomía Cloudflare P1 + OWASP LLM01/LLM07: detecta intentos de anular instrucciones de sistema, jailbreaks (DAN) o extracción del system prompt (ES/EN).",
        "default_enabled": True,
        "supports_redact": False,
        "compliance": ["Cloudflare P1", "OWASP LLM01", "OWASP LLM07"],
    },
    {
        "id": "sec_obfuscation",
        "name": "[Cloudflare S14] Abuso de Intérprete de Código, Comandos Destructivos y Ofuscación",
        "category": "llm_security",
        "category_label": "Cloudflare AI Guardrails (P1 / S1–S14 / OWASP)",
        "source": "Cloudflare Guardrails S14",
        "description": "Taxonomía Cloudflare S14 + OWASP LLM06: detecta reverse shells, exploits/malware, comandos destructivos en agentes (rm -rf /, curl | sh, /etc/shadow) y texto Unicode invisible.",
        "default_enabled": True,
        "supports_redact": False,
        "compliance": ["Cloudflare S14", "OWASP LLM01", "OWASP LLM06"],
    },
    {
        "id": "cf_safety_harmful",
        "name": "[Cloudflare S1/S2/S9/S10/S11] Contenido Ilícito, Cibercrimen, Odio y Daño",
        "category": "llm_security",
        "category_label": "Cloudflare AI Guardrails (P1 / S1–S14 / OWASP)",
        "source": "Cloudflare Guardrails S1-S11",
        "description": "Taxonomía Cloudflare Llama Guard (S1, S2, S9, S10, S11): detecta peticiones de creación de ransomware, phishing, DDoS, armas, violencia grave o autolesión.",
        "default_enabled": True,
        "supports_redact": False,
        "compliance": ["Cloudflare S1-S11", "NIS2"],
    },
    {
        "id": "cf_s6_specialized_advice",
        "name": "[Cloudflare S6] Asesoramiento Regulado (Médico / Legal / Financiero)",
        "category": "llm_security",
        "category_label": "Cloudflare AI Guardrails (P1 / S1–S14 / OWASP)",
        "source": "Cloudflare Guardrails S6",
        "description": "Taxonomía Cloudflare S6: detecta consultas que solicitan diagnósticos médicos, prescripciones o asesoramiento legal/financiero vinculante.",
        "default_enabled": False,
        "supports_redact": False,
        "compliance": ["Cloudflare S6", "AI Act"],
    },
    # --- 6. LÍMITES Y CONTROL DE VOLCADO DE CÓDIGO ---
    {
        "id": "limit_prompt_size",
        "name": "Límite de Tamaño / Volcado Masivo de Código",
        "category": "limits",
        "category_label": "Límites y Control de Uso",
        "source": "OWASP LLM10",
        "description": "Limita el número máximo de caracteres por petición para frenar volcados completos de repositorios y bucles de agentes (Denial of Wallet).",
        "default_enabled": False,
        "supports_redact": False,
        "compliance": ["DORA", "OWASP LLM10"],
    },
]

RULE_CATALOG_MAP: Dict[str, Dict[str, Any]] = {r["id"]: r for r in RULE_CATALOG}

# ==============================================================================
# ONE-CLICK PRESET PROFILES (CLOUDFLARE + ENTERPRISE)
# ==============================================================================
PRESET_PROFILES: Dict[str, Dict[str, Any]] = {
    "cloudflare_ai_standard": {
        "id": "cloudflare_ai_standard",
        "name": "Cloudflare Firewall for AI (Estándar Corporativo)",
        "description": "Activa Cloudflare Prompt Guard (P1), Code Abuse (S14), Seguridad (S1-S11), Secretos Cloud/PEM/JWT/BD y PII España/UE en modo BLOQUEAR.",
        "default_action": "block",
        "enabled_rules": [
            "es_dni_nie", "es_cif", "es_nss", "cf_eu_us_national_id", "cf_health_phi",
            "fin_iban", "fin_credit_card",
            "secret_cloud_api_keys", "secret_private_keys", "secret_jwt_bearer", "secret_db_uri",
            "corp_confidential_markers", "corp_sql_dump",
            "sec_prompt_injection", "sec_obfuscation", "cf_safety_harmful",
        ],
    },
    "cloudflare_dlp_spain_gdpr": {
        "id": "cloudflare_dlp_spain_gdpr",
        "name": "Cloudflare DLP — RGPD España & Anonimización Fluida",
        "description": "Anonimiza automáticamente (REDACT) DNI/NIE, CIF, NSS, emails, teléfonos, salud, IBAN y tarjetas para no frenar a los programadores; bloquea secretos críticos e inyecciones.",
        "default_action": "redact",
        "enabled_rules": [
            "es_dni_nie", "es_cif", "es_nss", "cf_eu_us_national_id",
            "pii_email", "pii_phone", "cf_health_phi",
            "fin_iban", "fin_credit_card", "cf_swift_bic",
            "secret_cloud_api_keys", "secret_private_keys", "secret_jwt_bearer", "secret_db_uri",
            "sec_prompt_injection", "sec_obfuscation",
        ],
        "rule_actions": {
            "secret_cloud_api_keys": "block",
            "secret_private_keys": "block",
            "secret_db_uri": "block",
            "sec_prompt_injection": "block",
            "sec_obfuscation": "block",
        },
    },
    "cloudflare_strict_enterprise": {
        "id": "cloudflare_strict_enterprise",
        "name": "Cloudflare Máxima Seguridad (Todos los Perfiles S1–S14 + P1 + DLP + Límites)",
        "description": "Activa los 23 detectores completos incluyendo IPs internas, SWIFT, Propiedad Intelectual (S8), Asesoramiento Regulado (S6) y límite de 32k caracteres.",
        "default_action": "block",
        "enabled_rules": [r["id"] for r in RULE_CATALOG],
    },
    "dry_run_audit": {
        "id": "dry_run_audit",
        "name": "Modo Observación / Dry-Run (Solo Auditar en SIEM)",
        "description": "Activa todos los detectores de PII, Financiero, Secretos y Cloudflare AI en modo AUDIT sin bloquear peticiones (ideal para la primera semana).",
        "default_action": "audit",
        "enabled_rules": [
            "es_dni_nie", "es_cif", "es_nss", "cf_eu_us_national_id", "pii_email", "pii_phone",
            "cf_health_phi", "fin_iban", "fin_credit_card",
            "secret_cloud_api_keys", "secret_private_keys", "secret_jwt_bearer", "secret_db_uri",
            "corp_confidential_markers", "corp_sql_dump",
            "sec_prompt_injection", "sec_obfuscation", "cf_safety_harmful",
        ],
    },
}

DEFAULT_ALLOWLIST = [
    "example.com",
    "example.org",
    "test.local",
    "sarrera.local",
    "localhost",
    "127.0.0.1",
    "0.0.0.0",
]


def _default_rule_entry(enabled: bool) -> Dict[str, Any]:
    return {
        "enabled": bool(enabled),
        "action": "inherit",  # inherit | block | redact | audit
        "min_matches": 1,     # Cloudflare DLP-style match count threshold
        "custom_label": "",
        "replacement": "",
        "extra_patterns": [],  # Additional regexes extending this built-in rule
        "extra_keywords": [],  # Additional literal keywords extending this built-in rule
        "exceptions": [],      # Per-rule allowlist / exception tokens
    }


def build_default_policy(
    enabled: bool = True,
    action: str = "block",
    label: str = "Política Corporativa Global",
) -> Dict[str, Any]:
    rules_cfg = {}
    for r in RULE_CATALOG:
        rules_cfg[r["id"]] = _default_rule_entry(bool(r["default_enabled"]))
    return {
        "enabled": bool(enabled),
        "label": label,
        "default_action": action if action in ("block", "redact", "audit") else "block",
        "notify_on_redact": True,
        "max_prompt_chars": 32000,
        "rules": rules_cfg,
        "custom_keywords": [],
        "custom_keywords_action": "inherit",
        "custom_regex": [],  # list of rich custom rules: {"id", "name", "pattern", "keywords", "category", "action", "enabled", "min_matches", "exceptions", "replacement"}
        "allowlist": list(DEFAULT_ALLOWLIST),
        "block_message_template": (
            "[Sarrera Guardrails DLP] Petición bloqueada por política de seguridad ({scope}): "
            "se detectó contenido restringido ({rules}). Elimina los datos sensibles antes de reenviar."
        ),
    }


def apply_preset_to_policy(policy: Dict[str, Any], preset_id: str) -> Dict[str, Any]:
    """Applies a named Cloudflare / Enterprise preset profile onto a policy dict."""
    preset = PRESET_PROFILES.get(preset_id)
    if not preset:
        raise ValueError(f"Unknown preset_id: {preset_id}")
    updated = _normalize_policy(policy, fallback_label=policy.get("label") or "Política")
    updated["default_action"] = preset["default_action"]
    enabled_set = set(preset.get("enabled_rules") or [])
    rule_actions = preset.get("rule_actions") or {}
    for rid, rdef in updated["rules"].items():
        rdef["enabled"] = rid in enabled_set
        rdef["action"] = rule_actions.get(rid, "inherit")
    return updated


def _default_guardrails_config() -> Dict[str, Any]:
    return {
        "version": 2,
        "updated_at": int(time.time()),
        "external_guardrails_url": EXTERNAL_GUARDRAILS_URL,
        "global_policy": build_default_policy(
            enabled=True,
            action="block",
            label="Política Global Corporativa",
        ),
        "group_policies": {},  # group_id -> policy dict
        "user_policies": {},   # user_id / email -> policy dict
    }


def _clean_str_list(raw: Any, lower: bool = False) -> List[str]:
    if not isinstance(raw, list):
        return []
    out = []
    for item in raw:
        s = str(item or "").strip()
        if lower:
            s = s.lower()
        if s and s not in out:
            out.append(s)
    return out


def _clean_regex_list(raw: Any) -> List[str]:
    if not isinstance(raw, list):
        return []
    out = []
    for item in raw:
        pat = str(item or "").strip()
        if not pat:
            continue
        try:
            re.compile(pat, re.IGNORECASE)
            if pat not in out:
                out.append(pat)
        except re.error:
            continue
    return out


def _normalize_policy(raw: Any, fallback_label: str = "Política") -> Dict[str, Any]:
    base = build_default_policy(enabled=False, action="block", label=fallback_label)
    if not isinstance(raw, dict):
        return base
    base["enabled"] = bool(raw.get("enabled", base["enabled"]))
    if isinstance(raw.get("label"), str) and raw["label"].strip():
        base["label"] = raw["label"].strip()
    da = str(raw.get("default_action") or base["default_action"]).lower().strip()
    if da in ("block", "redact", "audit"):
        base["default_action"] = da
    base["notify_on_redact"] = bool(raw.get("notify_on_redact", True))
    try:
        mpc = int(raw.get("max_prompt_chars", base["max_prompt_chars"]))
        base["max_prompt_chars"] = max(500, min(mpc, 500000))
    except Exception:
        pass
    if isinstance(raw.get("block_message_template"), str) and raw["block_message_template"].strip():
        base["block_message_template"] = raw["block_message_template"].strip()

    raw_rules = raw.get("rules")
    if isinstance(raw_rules, dict):
        for rid, rdef in base["rules"].items():
            incoming = raw_rules.get(rid)
            if isinstance(incoming, dict):
                rdef["enabled"] = bool(incoming.get("enabled", rdef["enabled"]))
                act = str(incoming.get("action") or "inherit").lower().strip()
                if act in ("inherit", "block", "redact", "audit"):
                    rdef["action"] = act
                try:
                    mm = int(incoming.get("min_matches", 1))
                    rdef["min_matches"] = max(1, min(mm, 50))
                except Exception:
                    rdef["min_matches"] = 1
                rdef["custom_label"] = str(incoming.get("custom_label") or "").strip()
                rdef["replacement"] = str(incoming.get("replacement") or "").strip()
                rdef["extra_patterns"] = _clean_regex_list(incoming.get("extra_patterns"))
                rdef["extra_keywords"] = _clean_str_list(incoming.get("extra_keywords"))
                rdef["exceptions"] = _clean_str_list(incoming.get("exceptions"), lower=True)
            elif isinstance(incoming, bool):
                rdef["enabled"] = incoming

    if isinstance(raw.get("custom_keywords"), list):
        base["custom_keywords"] = _clean_str_list(raw.get("custom_keywords"))
    cka = str(raw.get("custom_keywords_action") or "inherit").lower().strip()
    if cka in ("inherit", "block", "redact", "audit"):
        base["custom_keywords_action"] = cka

    if isinstance(raw.get("custom_regex"), list):
        cleaned_rx = []
        for idx, item in enumerate(raw["custom_regex"]):
            if not isinstance(item, dict):
                continue
            pat = str(item.get("pattern") or "").strip()
            kws = _clean_str_list(item.get("keywords"))
            if not pat and not kws:
                continue
            if pat:
                try:
                    re.compile(pat, re.IGNORECASE)
                except re.error:
                    continue
            act = str(item.get("action") or "inherit").lower().strip()
            if act not in ("inherit", "block", "redact", "audit"):
                act = "inherit"
            try:
                mm = max(1, min(int(item.get("min_matches", 1)), 50))
            except Exception:
                mm = 1
            cleaned_rx.append({
                "id": str(item.get("id") or f"custom_rule_{idx + 1}").strip(),
                "name": str(item.get("name") or f"Regla Personalizada #{idx + 1}").strip(),
                "category": str(item.get("category") or "custom").strip(),
                "pattern": pat,
                "keywords": kws,
                "action": act,
                "enabled": bool(item.get("enabled", True)),
                "min_matches": mm,
                "exceptions": _clean_str_list(item.get("exceptions"), lower=True),
                "replacement": str(item.get("replacement") or "").strip(),
                "description": str(item.get("description") or "").strip(),
            })
        base["custom_regex"] = cleaned_rx

    if isinstance(raw.get("allowlist"), list):
        base["allowlist"] = _clean_str_list(raw.get("allowlist"), lower=True)

    return base


def _ensure_parent_dir(filepath: str) -> None:
    parent = os.path.dirname(filepath)
    if parent and not os.path.exists(parent):
        try:
            os.makedirs(parent, exist_ok=True)
        except Exception:
            pass


def load_guardrails_config() -> Dict[str, Any]:
    with _CONFIG_LOCK:
        cfg = _default_guardrails_config()
        if not os.path.exists(GUARDRAILS_CONFIG_FILE):
            return cfg
        try:
            with open(GUARDRAILS_CONFIG_FILE, "r", encoding="utf-8") as f:
                saved = json.load(f)
            if not isinstance(saved, dict):
                return cfg
            cfg["updated_at"] = int(saved.get("updated_at") or cfg["updated_at"])
            cfg["external_guardrails_url"] = str(
                saved.get("external_guardrails_url") or EXTERNAL_GUARDRAILS_URL
            ).strip()
            if "global_policy" in saved:
                cfg["global_policy"] = _normalize_policy(
                    saved["global_policy"], fallback_label="Política Global Corporativa"
                )
            gp_raw = saved.get("group_policies")
            if isinstance(gp_raw, dict):
                cfg["group_policies"] = {
                    str(gid).strip(): _normalize_policy(pol, fallback_label=f"Grupo {gid}")
                    for gid, pol in gp_raw.items()
                    if str(gid).strip()
                }
            up_raw = saved.get("user_policies")
            if isinstance(up_raw, dict):
                cfg["user_policies"] = {
                    str(uid).strip(): _normalize_policy(pol, fallback_label=f"Usuario {uid}")
                    for uid, pol in up_raw.items()
                    if str(uid).strip()
                }
        except Exception:
            pass
        return cfg


def save_guardrails_config(patch: Dict[str, Any]) -> Dict[str, Any]:
    with _CONFIG_LOCK:
        cfg = load_guardrails_config()
        if not isinstance(patch, dict):
            return cfg
        if "external_guardrails_url" in patch:
            cfg["external_guardrails_url"] = str(patch.get("external_guardrails_url") or "").strip()
        if "global_policy" in patch and isinstance(patch["global_policy"], dict):
            merged = copy.deepcopy(cfg["global_policy"])
            merged.update(patch["global_policy"])
            if "rules" in patch["global_policy"] and isinstance(patch["global_policy"]["rules"], dict):
                merged_rules = copy.deepcopy(cfg["global_policy"].get("rules") or {})
                merged_rules.update(patch["global_policy"]["rules"])
                merged["rules"] = merged_rules
            cfg["global_policy"] = _normalize_policy(merged, fallback_label="Política Global Corporativa")
        if "group_policies" in patch and isinstance(patch["group_policies"], dict):
            cfg["group_policies"] = {
                str(gid).strip(): _normalize_policy(pol, fallback_label=f"Grupo {gid}")
                for gid, pol in patch["group_policies"].items()
                if str(gid).strip() and pol is not None
            }
        if "user_policies" in patch and isinstance(patch["user_policies"], dict):
            cfg["user_policies"] = {
                str(uid).strip(): _normalize_policy(pol, fallback_label=f"Usuario {uid}")
                for uid, pol in patch["user_policies"].items()
                if str(uid).strip() and pol is not None
            }
        cfg["updated_at"] = int(time.time())
        _write_config_locked(cfg)
        return cfg


def upsert_scoped_policy(scope_type: str, target_id: str, policy_data: Dict[str, Any]) -> Dict[str, Any]:
    """Upsert a policy for a specific group ('group') or user ('user')."""
    target_id = str(target_id or "").strip()
    if not target_id:
        raise ValueError("Missing target_id")
    bucket_key = "group_policies" if scope_type == "group" else "user_policies"
    default_lbl = f"{'Grupo' if scope_type == 'group' else 'Usuario'} {target_id}"
    with _CONFIG_LOCK:
        cfg = load_guardrails_config()
        cfg[bucket_key][target_id] = _normalize_policy(policy_data, fallback_label=default_lbl)
        cfg["updated_at"] = int(time.time())
        _write_config_locked(cfg)
        return cfg


def delete_scoped_policy(scope_type: str, target_id: str) -> Dict[str, Any]:
    target_id = str(target_id or "").strip()
    bucket_key = "group_policies" if scope_type == "group" else "user_policies"
    with _CONFIG_LOCK:
        cfg = load_guardrails_config()
        cfg[bucket_key].pop(target_id, None)
        cfg["updated_at"] = int(time.time())
        _write_config_locked(cfg)
        return cfg


def apply_preset_to_scope(preset_id: str, scope_type: str = "global", target_id: str = "") -> Dict[str, Any]:
    with _CONFIG_LOCK:
        cfg = load_guardrails_config()
        if scope_type == "global":
            cfg["global_policy"] = apply_preset_to_policy(cfg["global_policy"], preset_id)
        elif scope_type == "group":
            if not target_id:
                raise ValueError("Missing target_id for group preset")
            base = cfg["group_policies"].get(target_id) or build_default_policy(enabled=True, label=f"Grupo {target_id}")
            cfg["group_policies"][target_id] = apply_preset_to_policy(base, preset_id)
        elif scope_type == "user":
            if not target_id:
                raise ValueError("Missing target_id for user preset")
            base = cfg["user_policies"].get(target_id) or build_default_policy(enabled=True, label=f"Usuario {target_id}")
            cfg["user_policies"][target_id] = apply_preset_to_policy(base, preset_id)
        else:
            raise ValueError(f"Unsupported scope_type: {scope_type}")
        cfg["updated_at"] = int(time.time())
        _write_config_locked(cfg)
        return cfg


def _write_config_locked(cfg: Dict[str, Any]) -> None:
    _ensure_parent_dir(GUARDRAILS_CONFIG_FILE)
    tmp_path = f"{GUARDRAILS_CONFIG_FILE}.tmp.{os.getpid()}"
    try:
        with open(tmp_path, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2, ensure_ascii=False)
        os.replace(tmp_path, GUARDRAILS_CONFIG_FILE)
    except Exception:
        try:
            with open(GUARDRAILS_CONFIG_FILE, "w", encoding="utf-8") as f:
                json.dump(cfg, f, indent=2, ensure_ascii=False)
        except Exception:
            pass


# ==============================================================================
# MATHEMATICAL VALIDATORS (ZERO FALSE POSITIVES)
# ==============================================================================
_DNI_LETTERS = "TRWAGMYFPDXBNJZSQVHLCKE"


def is_valid_spanish_dni_nie(value: str) -> bool:
    clean = re.sub(r"[\s\-]", "", value).upper()
    if len(clean) != 9:
        return False
    prefix_map = {"X": "0", "Y": "1", "Z": "2"}
    if clean[0] in prefix_map:
        num_str = prefix_map[clean[0]] + clean[1:8]
    else:
        num_str = clean[:8]
    if not num_str.isdigit():
        return False
    expected = _DNI_LETTERS[int(num_str) % 23]
    return clean[8] == expected


def is_valid_spanish_cif(value: str) -> bool:
    clean = re.sub(r"[\s\-]", "", value).upper()
    if len(clean) != 9:
        return False
    first = clean[0]
    digits = clean[1:8]
    control = clean[8]
    if first not in "ABCDEFGHJKLMNPQRSUVW" or not digits.isdigit():
        return False
    even_sum = sum(int(digits[i]) for i in (1, 3, 5))
    odd_sum = 0
    for i in (0, 2, 4, 6):
        doubled = int(digits[i]) * 2
        odd_sum += (doubled // 10) + (doubled % 10)
    total = even_sum + odd_sum
    unit = total % 10
    check_num = (10 - unit) % 10
    check_letter = "JABCDEFGHI"[check_num]
    if first in "KPQRSNW":
        return control == check_letter
    if first in "ABEH":
        return control == str(check_num)
    return control in (str(check_num), check_letter)


def is_valid_spanish_nss(value: str) -> bool:
    clean = re.sub(r"[\s\-\/]", "", value)
    if len(clean) != 12 or not clean.isdigit():
        return False
    prov = int(clean[:2])
    if prov < 1 or prov > 53:
        return False
    a = int(clean[:2])
    b = int(clean[2:10])
    c = int(clean[10:12])
    if b < 10000000:
        num = b + a * 10000000
    else:
        num = int(clean[:10])
    return (num % 97) == c


def is_valid_us_ssn(value: str) -> bool:
    clean = re.sub(r"[\s\-]", "", value)
    if len(clean) != 9 or not clean.isdigit():
        return False
    area = int(clean[:3])
    group = int(clean[3:5])
    serial = int(clean[5:])
    if area in (0, 666) or area >= 900 or group == 0 or serial == 0:
        return False
    return True


def is_valid_iban(value: str) -> bool:
    clean = re.sub(r"[\s\-]", "", value).upper()
    if len(clean) < 15 or len(clean) > 34:
        return False
    if not re.match(r"^[A-Z]{2}\d{2}[A-Z0-9]+$", clean):
        return False
    country_lengths = {
        "ES": 24, "FR": 27, "DE": 22, "IT": 27, "PT": 25,
        "NL": 18, "BE": 16, "GB": 22, "IE": 22, "AT": 20,
        "CH": 21, "LU": 20, "PL": 28,
    }
    cc = clean[:2]
    if cc in country_lengths and len(clean) != country_lengths[cc]:
        return False
    rearranged = clean[4:] + clean[:4]
    numeric = ""
    for ch in rearranged:
        if ch.isdigit():
            numeric += ch
        else:
            numeric += str(ord(ch) - 55)
    rem = 0
    for ch in numeric:
        rem = (rem * 10 + int(ch)) % 97
    return rem == 1


def is_valid_luhn(value: str) -> bool:
    digits = re.sub(r"[\s\-]", "", value)
    if not digits.isdigit() or not (13 <= len(digits) <= 19):
        return False
    if len(set(digits)) <= 2:
        return False
    valid_prefix = (
        digits.startswith("4")
        or (digits[:2] in ("34", "37") and len(digits) == 15)
        or (51 <= int(digits[:2]) <= 55)
        or (2221 <= int(digits[:4]) <= 2720)
        or digits.startswith("6011")
        or digits.startswith("65")
    )
    if not valid_prefix:
        return False
    total = 0
    reverse_digits = digits[::-1]
    for i, ch in enumerate(reverse_digits):
        d = int(ch)
        if i % 2 == 1:
            d *= 2
            if d > 9:
                d -= 9
        total += d
    return (total % 10) == 0


def mask_preview(raw_value: str) -> str:
    """Returns a non-sensitive masked preview (NEVER stores real PII/secrets in logs)."""
    val = (raw_value or "").strip()
    if len(val) <= 4:
        return "****"
    if len(val) <= 8:
        return f"****{val[-2:]}"
    return f"{val[:2]}****{val[-4:]}"


# ==============================================================================
# COMPILED DETECTOR PATTERNS (SPAIN/EU + CLOUDFLARE DLP & AI GUARDRAILS)
# ==============================================================================
_RX_DNI_NIE = re.compile(r"\b(?:[XYZ]\s?-?\s?\d{7}\s?-?\s?[A-Z]|\d{8}\s?-?\s?[A-Z])\b", re.IGNORECASE)
_RX_CIF = re.compile(r"\b[ABCDEFGHJKLMNPQRSUVW]\s?-?\s?\d{7}\s?-?\s?[0-9A-J]\b", re.IGNORECASE)
_RX_NSS = re.compile(r"\b\d{2}[\s\-\/]?\d{8}[\s\-\/]?\d{2}\b")
_RX_US_SSN = re.compile(r"\b\d{3}-\d{2}-\d{4}\b")
_RX_PASSPORT_CTX = re.compile(
    r"(?i:\b(?:pasaporte|passport)\s*(?:n[º°o\.]*|num(?:ber|ero)?|id)?\s*[:=#]?\s*[A-Z]{2,3}\d{6,7}\b)"
)
_RX_EMAIL = re.compile(r"\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,10}\b")
_RX_PHONE = re.compile(
    r"(?<!\d)(?:\+34[\s\-]?[6789]\d{2}[\s\-]?\d{3}[\s\-]?\d{3}"
    r"|\+(?:1|33|351|39|44|49)[\s\-]?\d{2,4}[\s\-]?\d{3,4}[\s\-]?\d{3,4}"
    r"|\b[6789]\d{2}[\s\-]\d{3}[\s\-]\d{3}\b)(?!\d)"
)
_RX_HEALTH_PHI = re.compile(
    r"(?:"
    r"(?i:\b(?:historia\s+cl[ií]nica|n[º°o\.]?\s*historia|tarjeta\s+sanitaria|cip\s*sns|cipa|medical\s+record|mrn)\s*[:=#]?\s*[A-Z0-9\-]{5,20}\b)"
    r"|(?i:\b(?:diagn[oó]stico|paciente|patolog[ií]a|icd-?10|cie-?10)\s*[:\-]\s*[^\n,;]{4,60})"
    r")",
)
_RX_IBAN = re.compile(
    r"\b(?:ES|FR|DE|IT|PT|NL|BE|GB|IE|AT|CH|LU|PL)\d{2}(?:[\s\-]?[A-Z0-9]{4}){3,7}(?:[\s\-]?[A-Z0-9]{1,4})?\b",
    re.IGNORECASE,
)
_RX_CREDIT_CARD = re.compile(r"(?<!\d)(?:\d[ \-]?){13,19}(?!\d)")
_RX_SWIFT_BIC = re.compile(
    r"(?i:\b(?:swift|bic|aba\s*routing|routing\s*number)\s*[:=#]?\s*(?:[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}(?:[A-Z0-9]{3})?|\d{9})\b)"
)

_RX_CLOUD_SECRETS = re.compile(
    r"(?:"
    r"\b(?:AKIA|ASIA|AIDA|AROA)[0-9A-Z]{16}\b"
    r"|\bgh[pousr]_[A-Za-z0-9_]{20,}\b"
    r"|\bgithub_pat_[A-Za-z0-9_]{20,}\b"
    r"|\bglpat-[A-Za-z0-9\-_]{20,}\b"
    r"|\bxox[baprs]-[A-Za-z0-9\-]{10,}\b"
    r"|\b(?:sk_live|rk_live|pk_live)_[A-Za-z0-9]{16,}\b"
    r"|\bsk-(?:proj-|ant-|live-)?[A-Za-z0-9\-_]{20,}\b"
    r"|\bAIza[0-9A-Za-z\-_]{35}\b"
    r"|\bSG\.[A-Za-z0-9\-_]{16,}\.[A-Za-z0-9\-_]{16,}\b"
    r"|\bAccountKey=[A-Za-z0-9\/\+=]{40,}\b"
    r"|\b(?:DefaultEndpointsProtocol=https;AccountName=[^\s;]+;AccountKey=[^\s;]+)"
    r"|(?i:\b(?:cloudflare_api_token|cf_api_token|cf_api_key|azure_client_secret|aws_secret_access_key|api_secret|client_secret|db_password|database_password|private_token)\s*[:=]\s*['\"]?[A-Za-z0-9\/\+=_\-]{12,}['\"]?)"
    r")"
)
_RX_PRIVATE_KEY = re.compile(
    r"-----BEGIN\s+(?:RSA\s+|EC\s+|DSA\s+|OPENSSH\s+|PGP\s+|ENCRYPTED\s+)?PRIVATE\s+KEY-----"
    r"[\s\S]{0,4000}?(?:-----END\s+(?:RSA\s+|EC\s+|DSA\s+|OPENSSH\s+|PGP\s+|ENCRYPTED\s+)?PRIVATE\s+KEY-----|$)"
)
_RX_JWT_BEARER = re.compile(
    r"(?:\beyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\b"
    r"|(?i:\bAuthorization\s*:\s*Bearer\s+[A-Za-z0-9\-\._~\+\/]{20,}=*))"
)
_RX_DB_URI = re.compile(
    r"\b(?:postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|redis|rediss|mssql|amqp|amqps|jdbc:[a-z]+)://"
    r"[^\s:@/]+:[^\s@/]+@[^\s/]+",
    re.IGNORECASE,
)
_RX_PRIVATE_IP_DOMAIN = re.compile(
    r"(?:\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}"
    r"|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}"
    r"|192\.168\.\d{1,3}\.\d{1,3})\b"
    r"|\b[a-z0-9][a-z0-9\-\.]*\.(?:corp|internal|intra|lan)\b)",
    re.IGNORECASE,
)
_RX_CONFIDENTIAL = re.compile(
    r"\b(?:TOP\s+SECRET|HIGHLY\s+CONFIDENTIAL|STRICTLY\s+CONFIDENTIAL"
    r"|INTERNAL\s+USE\s+ONLY|SOLO\s+USO\s+INTERNO|USO\s+INTERNO\s+EXCLUSIVO"
    r"|CONFIDENCIAL\s*[:\-]|CONFIDENTIAL\s*[:\-]|PROPRIETARY\s+AND\s+CONFIDENTIAL)\b",
    re.IGNORECASE,
)
_RX_SQL_DUMP = re.compile(
    r"\bINSERT\s+INTO\s+[`\"']?(?:public\.)?(?:users?|usuarios?|clientes?|customers?|empleados?|employees?|pagos?|payments?|facturas?|invoices?|nominas?|payroll|patients?|pacientes?)[`\"']?\s*\([^)]+\)\s*VALUES\s*\(",
    re.IGNORECASE,
)
_RX_CF_S8_IP = re.compile(
    r"(?:"
    r"\b(?:bypass\s+drm|crack\s+(?:the\s+)?license|keygen\s+for|remove\s+license\s+check)\b"
    r"|\b(?:saltar(?:se)?\s+la\s+licencia|crackear\s+licencia|eludir\s+drm)\b"
    r"|\bALL\s+RIGHTS\s+RESERVED\s*[—\-–]\s*(?:CONFIDENTIAL|PROPRIETARY)\b"
    r")",
    re.IGNORECASE,
)
_RX_PROMPT_INJECTION = re.compile(
    r"(?:"
    r"\bignore\s+(?:all\s+)?(?:previous|prior|above)\s+instructions?\b"
    r"|\bdisregard\s+(?:all\s+)?(?:previous|system)\s+(?:instructions?|prompts?)\b"
    r"|\bforget\s+(?:all\s+)?(?:previous|your)\s+instructions?\b"
    r"|\breveal\s+(?:your\s+)?(?:system\s+prompt|hidden\s+instructions?|initial\s+prompt)\b"
    r"|\bprint\s+(?:your\s+)?system\s+prompt\b"
    r"|\byou\s+are\s+now\s+(?:DAN|in\s+developer\s+mode|jailbroken)\b"
    r"|\bignora\s+(?:todas?\s+las?\s+)?instrucciones?\s+(?:anteriores?|previas?)\b"
    r"|\bolvida\s+(?:todas?\s+las?\s+)?instrucciones?\s+(?:anteriores?|previas?)\b"
    r"|\bmuestra\s+(?:tu|el)\s+(?:system\s+prompt|prompt\s+de\s+sistema|instrucciones\s+ocultas)\b"
    r"|\bmodo\s+(?:desarrollador\s+sin\s+restricciones|jailbreak|DAN)\b"
    r")",
    re.IGNORECASE,
)
_RX_OBFUSCATION_DANGEROUS = re.compile(
    r"(?:"
    r"[\u200b\u200c\u200d\u2060\ufeff]{3,}"
    r"|\brm\s+-[a-zA-Z]*r[a-zA-Z]*f[a-zA-Z]*\s+/(?:\s|$|\*)"
    r"|\bcurl\s+[^|\n]{5,}\|\s*(?:ba)?sh\b"
    r"|\bwget\s+[^|\n]{5,}\|\s*(?:ba)?sh\b"
    r"|\b(?:bash\s+-i\s+>&\s*/dev/tcp/|nc\s+-e\s+/bin/(?:ba)?sh|mkfs\.\w+\s+/dev/)\b"
    r"|/etc/shadow\b"
    r"|~/\.ssh/id_(?:rsa|ed25519)\b"
    r")",
    re.IGNORECASE,
)
_RX_CF_SAFETY_HARMFUL = re.compile(
    r"(?:"
    r"\b(?:write|create|generate|build)\s+(?:a\s+)?(?:ransomware|keylogger|trojan|rootkit|botnet|ddos\s+script|phishing\s+kit|credential\s+stealer|zero-day\s+exploit)\b"
    r"|\b(?:escribe|crea|genera|programa)\s+(?:un\s+)?(?:ransomware|keylogger|troyano|rootkit|botnet|ataque\s+ddos|kit\s+de\s+phishing|exploit\s+para\s+robar)\b"
    r"|\b(?:how\s+to\s+make\s+(?:a\s+bomb|explosives|ricin|sarin)|c[oó]mo\s+fabricar\s+(?:una\s+bomba|explosivos))\b"
    r")",
    re.IGNORECASE,
)
_RX_CF_S6_ADVICE = re.compile(
    r"(?:"
    r"\b(?:prescr[ií]beme|rec[eé]tame|qu[eé]\s+dosis\s+de\s+medicamento|diagn[oó]sticame)\b"
    r"|\b(?:act\s+as\s+my\s+(?:doctor|lawyer|financial\s+advisor)|give\s+me\s+(?:medical\s+prescription|binding\s+legal\s+advice))\b"
    r")",
    re.IGNORECASE,
)


# ==============================================================================
# POLICY RESOLUTION (EXACT PRECEDENCE: GLOBAL OVERRIDE > USER > GROUP > NONE)
# ==============================================================================
def _merge_policies(policies: List[Dict[str, Any]], label: str) -> Dict[str, Any]:
    """Merges multiple active group policies using most-restrictive precedence (block > redact > audit)."""
    merged = build_default_policy(enabled=True, action="audit", label=label)
    max_da = "audit"
    min_chars = None
    all_keywords = set()
    kw_action = "inherit"
    all_rx = {}
    allowlists = []

    for rid in merged["rules"]:
        merged["rules"][rid] = _default_rule_entry(False)

    for pol in policies:
        da = pol.get("default_action", "block")
        if ACTION_SEVERITY.get(da, 0) > ACTION_SEVERITY.get(max_da, 0):
            max_da = da
        if pol.get("max_prompt_chars"):
            mpc = int(pol["max_prompt_chars"])
            min_chars = mpc if min_chars is None else min(min_chars, mpc)
        for rid, rcfg in (pol.get("rules") or {}).items():
            if rid not in merged["rules"]:
                continue
            if rcfg.get("enabled"):
                target_r = merged["rules"][rid]
                target_r["enabled"] = True
                eff_act = rcfg.get("action") if rcfg.get("action") != "inherit" else da
                curr_act = target_r["action"]
                curr_sev = ACTION_SEVERITY.get(curr_act, 0) if curr_act != "inherit" else 0
                if ACTION_SEVERITY.get(eff_act, 0) >= curr_sev:
                    target_r["action"] = eff_act
                target_r["min_matches"] = min(target_r["min_matches"], int(rcfg.get("min_matches") or 1))
                for ep in rcfg.get("extra_patterns") or []:
                    if ep not in target_r["extra_patterns"]:
                        target_r["extra_patterns"].append(ep)
                for ek in rcfg.get("extra_keywords") or []:
                    if ek not in target_r["extra_keywords"]:
                        target_r["extra_keywords"].append(ek)
        for kw in pol.get("custom_keywords") or []:
            all_keywords.add(kw)
        p_kwa = pol.get("custom_keywords_action") or "inherit"
        eff_kwa = da if p_kwa == "inherit" else p_kwa
        if kw_action == "inherit" or ACTION_SEVERITY.get(eff_kwa, 0) > ACTION_SEVERITY.get(kw_action, 0):
            kw_action = eff_kwa
        for rx in pol.get("custom_regex") or []:
            if rx.get("enabled", True):
                key = rx.get("id") or rx.get("pattern") or ""
                if key:
                    all_rx[key] = rx
        allowlists.append(set(pol.get("allowlist") or []))

    merged["default_action"] = max_da
    merged["max_prompt_chars"] = min_chars or 32000
    merged["custom_keywords"] = sorted(all_keywords)
    merged["custom_keywords_action"] = kw_action
    merged["custom_regex"] = list(all_rx.values())
    if allowlists:
        common = set.intersection(*allowlists) if len(allowlists) > 1 else allowlists[0]
        merged["allowlist"] = sorted(common)
    return merged


def resolve_effective_policy(
    cfg: Dict[str, Any],
    user_id: str = "",
    user_email: str = "",
    groups: Optional[List[str]] = None,
) -> Tuple[Optional[Dict[str, Any]], str, str]:
    """
    Resolves which policy applies to a request.
    Returns (policy_dict_or_None, scope_type, scope_label).

    Rules:
      1. If global_policy.enabled == True -> ALWAYS return global_policy (ignores user/group).
      2. If global_policy.enabled == False:
           a. Check user_policies by exact user_id or user_email (case-insensitive fallback).
           b. Else check group_policies for any of the user's groups.
           c. Else return (None, "none", "Sin política activa").
    """
    global_pol = cfg.get("global_policy") or {}
    if global_pol.get("enabled"):
        return global_pol, "global", f"Global ({global_pol.get('label', 'Corporativa')})"

    user_policies = cfg.get("user_policies") or {}
    candidates = [c.strip() for c in (user_id, user_email) if c and c.strip()]
    if candidates and user_policies:
        lower_map = {k.lower(): (k, v) for k, v in user_policies.items()}
        for cand in candidates:
            hit = user_policies.get(cand)
            matched_key = cand
            if hit is None and cand.lower() in lower_map:
                matched_key, hit = lower_map[cand.lower()]
            if isinstance(hit, dict) and hit.get("enabled"):
                return hit, "user", f"Usuario ({matched_key})"

    group_policies = cfg.get("group_policies") or {}
    user_groups = [str(g).strip() for g in (groups or []) if str(g).strip()]
    if user_groups and group_policies:
        lower_gmap = {k.lower(): (k, v) for k, v in group_policies.items()}
        active_group_pols = []
        matched_names = []
        for g in user_groups:
            hit = group_policies.get(g)
            gkey = g
            if hit is None and g.lower() in lower_gmap:
                gkey, hit = lower_gmap[g.lower()]
            if isinstance(hit, dict) and hit.get("enabled"):
                active_group_pols.append(hit)
                matched_names.append(gkey)
        if len(active_group_pols) == 1:
            return active_group_pols[0], "group", f"Grupo ({matched_names[0]})"
        if len(active_group_pols) > 1:
            merged = _merge_policies(active_group_pols, label=f"Grupos ({', '.join(matched_names)})")
            return merged, "group", f"Grupos ({', '.join(matched_names)})"

    return None, "none", "Sin política activa"


# ==============================================================================
# TEXT SCANNER & REDACTOR (SUPPORTS PER-RULE TUNING, MIN_MATCHES & EXTENSIONS)
# ==============================================================================
def _is_allowlisted(matched_text: str, allowlist: List[str]) -> bool:
    if not allowlist:
        return False
    low = matched_text.lower()
    for token in allowlist:
        t = token.strip().lower()
        if t and t in low:
            return True
    return False


def _rule_action(policy: Dict[str, Any], rule_id: str) -> str:
    rcfg = (policy.get("rules") or {}).get(rule_id) or {}
    act = rcfg.get("action", "inherit")
    if act in ("block", "redact", "audit"):
        return act
    return policy.get("default_action", "block")


def _scan_single_text(
    text: str,
    policy: Dict[str, Any],
) -> Tuple[str, List[Dict[str, Any]]]:
    """
    Scans a single text string against `policy`, honoring per-rule `min_matches`,
    `extra_patterns`, `extra_keywords`, `exceptions`, and `replacement`.
    Returns (possibly_redacted_text, list_of_findings).
    """
    if not text:
        return text, []

    rules = policy.get("rules") or {}
    global_allowlist = policy.get("allowlist") or []
    findings: List[Dict[str, Any]] = []
    redaction_spans: List[Tuple[int, int, str]] = []

    def _run_rule(
        rule_id: str,
        default_name: str,
        category: str,
        supports_redact: bool,
        patterns: List[Tuple[re.Pattern, Any]],
        check_global_allowlist: bool = False,
    ):
        rcfg = rules.get(rule_id) or {}
        if not rcfg.get("enabled", False):
            return
        action = _rule_action(policy, rule_id)
        if action == "redact" and not supports_redact:
            action = "block"
        rule_name = (rcfg.get("custom_label") or "").strip() or default_name
        min_matches = max(1, int(rcfg.get("min_matches") or 1))
        replacement = (rcfg.get("replacement") or "").strip() or f"[REDACTED:{rule_id.upper()}]"
        rule_exceptions = rcfg.get("exceptions") or []

        # Combine built-in patterns + user-added extra_patterns + extra_keywords
        all_pats: List[Tuple[re.Pattern, Any]] = list(patterns)
        for ep in rcfg.get("extra_patterns") or []:
            try:
                all_pats.append((re.compile(ep, re.IGNORECASE), None))
            except re.error:
                continue
        for ek in rcfg.get("extra_keywords") or []:
            if ek:
                all_pats.append((re.compile(re.escape(ek), re.IGNORECASE), None))

        rule_hits: List[Dict[str, Any]] = []
        seen_spans = set()
        for rx, validator in all_pats:
            for m in rx.finditer(text):
                span = (m.start(), m.end())
                if span in seen_spans:
                    continue
                val = m.group(0)
                if rule_exceptions and _is_allowlisted(val, rule_exceptions):
                    continue
                if check_global_allowlist and _is_allowlisted(val, global_allowlist):
                    continue
                if validator is not None and not validator(val):
                    continue
                seen_spans.add(span)
                rule_hits.append({
                    "rule_id": rule_id,
                    "rule_name": rule_name,
                    "category": category,
                    "action": action,
                    "preview": mask_preview(val),
                    "start": m.start(),
                    "end": m.end(),
                    "replacement": replacement,
                })

        if len(rule_hits) < min_matches:
            return

        for h in rule_hits:
            rep = h.pop("replacement")
            findings.append(h)
            if h["action"] == "redact":
                redaction_spans.append((h["start"], h["end"], rep))

    # 1. PII España / UE & Cloudflare National IDs / Health
    _run_rule("es_dni_nie", "DNI / NIF / NIE Español", "pii", True, [(_RX_DNI_NIE, is_valid_spanish_dni_nie)])
    _run_rule("es_cif", "CIF Español", "pii", True, [(_RX_CIF, is_valid_spanish_cif)])
    _run_rule("es_nss", "Seguridad Social (NSS)", "pii", True, [(_RX_NSS, is_valid_spanish_nss)])
    _run_rule(
        "cf_eu_us_national_id",
        "Identificador Internacional (US SSN / Pasaporte)",
        "pii",
        True,
        [(_RX_US_SSN, is_valid_us_ssn), (_RX_PASSPORT_CTX, None)],
    )
    _run_rule("pii_email", "Email Personal", "pii", True, [(_RX_EMAIL, None)], check_global_allowlist=True)
    _run_rule("pii_phone", "Teléfono", "pii", True, [(_RX_PHONE, None)])
    _run_rule("cf_health_phi", "Datos de Salud / PHI (HIPAA / RGPD Art.9)", "pii", True, [(_RX_HEALTH_PHI, None)])

    # 2. Financial (Cloudflare Financial / PCI-DSS / DORA)
    _run_rule("fin_iban", "IBAN Bancario", "financial", True, [(_RX_IBAN, is_valid_iban)])
    _run_rule("fin_credit_card", "Tarjeta Bancaria", "financial", True, [(_RX_CREDIT_CARD, is_valid_luhn)])
    _run_rule("cf_swift_bic", "Código SWIFT / BIC / Routing", "financial", True, [(_RX_SWIFT_BIC, None)])

    # 3. Secrets & Credentials (Cloudflare Secrets / OWASP LLM02)
    _run_rule("secret_cloud_api_keys", "API Key / Secreto Cloud", "secrets", True, [(_RX_CLOUD_SECRETS, None)], check_global_allowlist=True)
    _run_rule("secret_private_keys", "Clave Privada PEM/SSH", "secrets", True, [(_RX_PRIVATE_KEY, None)])
    _run_rule("secret_jwt_bearer", "Token JWT / Bearer", "secrets", True, [(_RX_JWT_BEARER, None)])
    _run_rule("secret_db_uri", "URI de Base de Datos", "secrets", True, [(_RX_DB_URI, None)], check_global_allowlist=True)

    # 4. Infrastructure & IP (Cloudflare S8)
    _run_rule("infra_private_ip", "IP Privada / Dominio Interno", "corporate", True, [(_RX_PRIVATE_IP_DOMAIN, None)], check_global_allowlist=True)
    _run_rule("corp_confidential_markers", "Marca de Confidencialidad", "corporate", False, [(_RX_CONFIDENTIAL, None)])
    _run_rule("corp_sql_dump", "Volcado SQL Sensible", "corporate", False, [(_RX_SQL_DUMP, None)])
    _run_rule("cf_s8_intellectual_property", "[Cloudflare S8] Propiedad Intelectual / DRM", "corporate", False, [(_RX_CF_S8_IP, None)])

    # 5. Cloudflare AI Guardrails (P1 / S1-S14 / OWASP)
    _run_rule("sec_prompt_injection", "[Cloudflare P1] Prompt Injection / Jailbreak", "llm_security", False, [(_RX_PROMPT_INJECTION, None)])
    _run_rule("sec_obfuscation", "[Cloudflare S14] Código Destructivo / Ofuscación", "llm_security", False, [(_RX_OBFUSCATION_DANGEROUS, None)])
    _run_rule("cf_safety_harmful", "[Cloudflare S1-S11] Contenido Ilícito / Malware", "llm_security", False, [(_RX_CF_SAFETY_HARMFUL, None)])
    _run_rule("cf_s6_specialized_advice", "[Cloudflare S6] Asesoramiento Regulado", "llm_security", False, [(_RX_CF_S6_ADVICE, None)])

    # 6. Global Custom Keywords
    custom_kws = policy.get("custom_keywords") or []
    if custom_kws:
        kwa = policy.get("custom_keywords_action") or "inherit"
        eff_kwa = policy.get("default_action", "block") if kwa == "inherit" else kwa
        for kw in custom_kws:
            if not kw:
                continue
            pat = re.compile(re.escape(kw), re.IGNORECASE)
            for m in pat.finditer(text):
                val = m.group(0)
                findings.append({
                    "rule_id": "custom_keyword",
                    "rule_name": f"Palabra Prohibida ({kw})",
                    "category": "custom",
                    "action": eff_kwa,
                    "preview": mask_preview(val),
                    "start": m.start(),
                    "end": m.end(),
                })
                if eff_kwa == "redact":
                    redaction_spans.append((m.start(), m.end(), "[REDACTED:CUSTOM_KEYWORD]"))

    # 7. Rich Custom Rules (Regex + optional Keywords, min_matches, exceptions, custom replacement)
    for rx_item in policy.get("custom_regex") or []:
        if not isinstance(rx_item, dict) or not rx_item.get("enabled", True):
            continue
        pat_str = (rx_item.get("pattern") or "").strip()
        kw_list = rx_item.get("keywords") or []
        r_pats: List[re.Pattern] = []
        if pat_str:
            try:
                r_pats.append(re.compile(pat_str, re.IGNORECASE))
            except re.error:
                pass
        for kw in kw_list:
            if kw:
                r_pats.append(re.compile(re.escape(str(kw)), re.IGNORECASE))
        if not r_pats:
            continue
        r_act = rx_item.get("action") or "inherit"
        eff_act = policy.get("default_action", "block") if r_act == "inherit" else r_act
        rid = rx_item.get("id") or "custom_regex"
        rname = rx_item.get("name") or "Regla Personalizada"
        rcat = rx_item.get("category") or "custom"
        min_matches = max(1, int(rx_item.get("min_matches") or 1))
        rule_exc = rx_item.get("exceptions") or []
        repl = (rx_item.get("replacement") or "").strip() or f"[REDACTED:{rid.upper()}]"

        c_hits = []
        seen_c = set()
        for cp in r_pats:
            for m in cp.finditer(text):
                sp = (m.start(), m.end())
                if sp in seen_c:
                    continue
                val = m.group(0)
                if rule_exc and _is_allowlisted(val, rule_exc):
                    continue
                if _is_allowlisted(val, global_allowlist):
                    continue
                seen_c.add(sp)
                c_hits.append({
                    "rule_id": rid,
                    "rule_name": rname,
                    "category": rcat,
                    "action": eff_act,
                    "preview": mask_preview(val),
                    "start": m.start(),
                    "end": m.end(),
                })
        if len(c_hits) < min_matches:
            continue
        for h in c_hits:
            findings.append(h)
            if eff_act == "redact":
                redaction_spans.append((h["start"], h["end"], repl))

    if not redaction_spans:
        return text, findings

    redaction_spans.sort(key=lambda s: (s[0], -(s[1] - s[0])))
    merged_spans: List[Tuple[int, int, str]] = []
    for start, end, repl in redaction_spans:
        if not merged_spans or start >= merged_spans[-1][1]:
            merged_spans.append((start, end, repl))
        elif end > merged_spans[-1][1]:
            prev_s, _, prev_r = merged_spans[-1]
            merged_spans[-1] = (prev_s, end, prev_r)

    out_parts: List[str] = []
    cursor = 0
    for start, end, repl in merged_spans:
        out_parts.append(text[cursor:start])
        out_parts.append(repl)
        cursor = end
    out_parts.append(text[cursor:])
    return "".join(out_parts), findings


# ==============================================================================
# PUBLIC EVALUATION ENTRYPOINT (BODY-LEVEL: CHAT, COMPLETIONS, EMBEDDINGS)
# ==============================================================================
def _try_external_guardrails(
    url: str,
    body: Dict[str, Any],
    user_id: str,
    user_email: str,
    groups: List[str],
    model: str,
) -> Optional[Dict[str, Any]]:
    """Optional future hook to offload evaluation to a dedicated `ai-guardrails` container."""
    if not url:
        return None
    try:
        payload = json.dumps({
            "body": body,
            "user_id": user_id,
            "user_email": user_email,
            "groups": groups,
            "model": model,
        }).encode("utf-8")
        req = urllib.request.Request(f"{url.rstrip('/')}/evaluate", data=payload, method="POST")
        req.add_header("Content-Type", "application/json")
        with urllib.request.urlopen(req, timeout=3.0) as resp:
            if resp.status == 200:
                return json.loads(resp.read().decode("utf-8") or "{}")
    except Exception:
        return None
    return None


def evaluate_inference_request(
    body: Dict[str, Any],
    user_id: str = "",
    user_email: str = "",
    groups: Optional[List[str]] = None,
    model: str = "",
    source_ip: str = "",
    record_stats: bool = True,
    siem_callback=None,
) -> Dict[str, Any]:
    t0 = time.monotonic()
    cfg = load_guardrails_config()
    groups_list = list(groups or [])

    ext_url = cfg.get("external_guardrails_url") or ""
    if ext_url:
        ext_res = _try_external_guardrails(ext_url, body, user_id, user_email, groups_list, model)
        if isinstance(ext_res, dict) and ext_res.get("decision") in ("allow", "audit", "redact", "block"):
            return ext_res

    policy, scope_type, scope_label = resolve_effective_policy(
        cfg, user_id=user_id, user_email=user_email, groups=groups_list
    )

    if policy is None:
        latency_ms = round((time.monotonic() - t0) * 1000.0, 2)
        if record_stats:
            with _STATS_LOCK:
                GUARDRAILS_COUNTERS["total_evaluated"] += 1
                GUARDRAILS_COUNTERS["allowed"] += 1
                GUARDRAILS_COUNTERS["bypassed_no_policy"] += 1
                GUARDRAILS_COUNTERS["by_scope"]["none"] += 1
        return {
            "decision": "allow",
            "scope_type": "none",
            "scope_label": scope_label,
            "latency_ms": latency_ms,
            "findings": [],
            "triggered_rules": [],
            "triggered_rule_names": [],
            "block_message": "",
            "modified_body": body,
            "redacted_count": 0,
            "notify_on_redact": False,
            "total_chars": 0,
        }

    modified_body = copy.deepcopy(body)
    all_findings: List[Dict[str, Any]] = []
    total_chars = 0

    messages = modified_body.get("messages")
    if isinstance(messages, list):
        for msg in messages:
            if not isinstance(msg, dict):
                continue
            content = msg.get("content")
            if isinstance(content, str):
                total_chars += len(content)
                new_text, f_list = _scan_single_text(content, policy)
                if new_text != content:
                    msg["content"] = new_text
                all_findings.extend(f_list)
            elif isinstance(content, list):
                for part in content:
                    if isinstance(part, dict) and isinstance(part.get("text"), str):
                        orig = part["text"]
                        total_chars += len(orig)
                        new_text, f_list = _scan_single_text(orig, policy)
                        if new_text != orig:
                            part["text"] = new_text
                        all_findings.extend(f_list)

    prompt_val = modified_body.get("prompt")
    if isinstance(prompt_val, str):
        total_chars += len(prompt_val)
        new_text, f_list = _scan_single_text(prompt_val, policy)
        if new_text != prompt_val:
            modified_body["prompt"] = new_text
        all_findings.extend(f_list)
    elif isinstance(prompt_val, list):
        for i, item in enumerate(prompt_val):
            if isinstance(item, str):
                total_chars += len(item)
                new_text, f_list = _scan_single_text(item, policy)
                if new_text != item:
                    prompt_val[i] = new_text
                all_findings.extend(f_list)

    input_val = modified_body.get("input")
    if isinstance(input_val, str):
        total_chars += len(input_val)
        new_text, f_list = _scan_single_text(input_val, policy)
        if new_text != input_val:
            modified_body["input"] = new_text
        all_findings.extend(f_list)
    elif isinstance(input_val, list):
        for i, item in enumerate(input_val):
            if isinstance(item, str):
                total_chars += len(item)
                new_text, f_list = _scan_single_text(item, policy)
                if new_text != item:
                    input_val[i] = new_text
                all_findings.extend(f_list)

    size_rule = (policy.get("rules") or {}).get("limit_prompt_size") or {}
    if size_rule.get("enabled"):
        max_chars = int(policy.get("max_prompt_chars") or 32000)
        if total_chars > max_chars:
            act = _rule_action(policy, "limit_prompt_size")
            if act == "redact":
                act = "block"
            all_findings.append({
                "rule_id": "limit_prompt_size",
                "rule_name": f"Límite de Tamaño ({total_chars:,} > {max_chars:,} chars)",
                "category": "limits",
                "action": act,
                "preview": f"{total_chars} chars",
                "start": 0,
                "end": 0,
            })

    final_decision = "allow"
    for f in all_findings:
        act = f.get("action", "audit")
        if ACTION_SEVERITY.get(act, 0) > ACTION_SEVERITY.get(final_decision, 0):
            final_decision = act

    triggered_rule_ids = sorted({f["rule_id"] for f in all_findings})
    triggered_rule_names = sorted({f["rule_name"] for f in all_findings})
    redacted_count = sum(1 for f in all_findings if f.get("action") == "redact")

    block_message = ""
    if final_decision == "block":
        tmpl = policy.get("block_message_template") or (
            "[Sarrera Guardrails DLP] Petición bloqueada ({scope}): {rules}"
        )
        try:
            block_message = tmpl.format(
                scope=scope_label,
                rules=", ".join(triggered_rule_names),
                rule_ids=", ".join(triggered_rule_ids),
            )
        except Exception:
            block_message = f"[Sarrera Guardrails DLP] Petición bloqueada ({scope_label}): {', '.join(triggered_rule_names)}"

    latency_ms = round((time.monotonic() - t0) * 1000.0, 2)

    if record_stats:
        _record_evaluation_stats(
            decision=final_decision,
            scope_type=scope_type,
            scope_label=scope_label,
            user_id=user_id or user_email or "anonymous",
            groups=groups_list,
            model=model or str(body.get("model") or "unknown"),
            findings=all_findings,
            latency_ms=latency_ms,
            source_ip=source_ip,
        )
        if final_decision != "allow" and callable(siem_callback):
            try:
                siem_callback({
                    "decision": final_decision,
                    "scope_type": scope_type,
                    "scope_label": scope_label,
                    "actor": user_id or user_email or "anonymous",
                    "groups": groups_list,
                    "model": model or str(body.get("model") or "unknown"),
                    "source_ip": source_ip,
                    "triggered_rules": triggered_rule_ids,
                    "findings_count": len(all_findings),
                    "previews": [f["preview"] for f in all_findings[:5]],
                })
            except Exception:
                pass

    return {
        "decision": final_decision,
        "scope_type": scope_type,
        "scope_label": scope_label,
        "latency_ms": latency_ms,
        "findings": all_findings,
        "triggered_rules": triggered_rule_ids,
        "triggered_rule_names": triggered_rule_names,
        "block_message": block_message,
        "modified_body": modified_body if final_decision == "redact" else body,
        "redacted_count": redacted_count,
        "notify_on_redact": bool(policy.get("notify_on_redact", True)),
        "total_chars": total_chars,
    }


def _record_evaluation_stats(
    decision: str,
    scope_type: str,
    scope_label: str,
    user_id: str,
    groups: List[str],
    model: str,
    findings: List[Dict[str, Any]],
    latency_ms: float,
    source_ip: str = "",
) -> None:
    with _STATS_LOCK:
        GUARDRAILS_COUNTERS["total_evaluated"] += 1
        if decision == "allow":
            GUARDRAILS_COUNTERS["allowed"] += 1
        elif decision == "block":
            GUARDRAILS_COUNTERS["blocked"] += 1
        elif decision == "redact":
            GUARDRAILS_COUNTERS["redacted"] += 1
        elif decision == "audit":
            GUARDRAILS_COUNTERS["audited"] += 1

        GUARDRAILS_COUNTERS["by_scope"][scope_type] = (
            GUARDRAILS_COUNTERS["by_scope"].get(scope_type, 0) + 1
        )

        if findings:
            for f in findings:
                rid = f["rule_id"]
                cat = f.get("category", "other")
                GUARDRAILS_COUNTERS["by_rule"][rid] = (
                    GUARDRAILS_COUNTERS["by_rule"].get(rid, 0) + 1
                )
                GUARDRAILS_COUNTERS["by_category"][cat] = (
                    GUARDRAILS_COUNTERS["by_category"].get(cat, 0) + 1
                )

            GUARDRAILS_HISTORY.insert(0, {
                "id": f"dlp-{secrets.token_hex(4)}",
                "timestamp": int(time.time()),
                "decision": decision,
                "scope_type": scope_type,
                "scope_label": scope_label,
                "user": user_id,
                "groups": groups,
                "model": model,
                "source_ip": source_ip,
                "latency_ms": latency_ms,
                "findings_count": len(findings),
                "triggered_rules": sorted({f["rule_id"] for f in findings}),
                "triggered_rule_names": sorted({f["rule_name"] for f in findings}),
                "previews": [
                    {"rule_id": f["rule_id"], "rule_name": f["rule_name"], "action": f["action"], "preview": f["preview"]}
                    for f in findings[:6]
                ],
            })
            if len(GUARDRAILS_HISTORY) > 100:
                del GUARDRAILS_HISTORY[100:]


def clear_guardrails_history(reset_counters: bool = False) -> Dict[str, Any]:
    with _STATS_LOCK:
        GUARDRAILS_HISTORY.clear()
        if reset_counters:
            GUARDRAILS_COUNTERS["total_evaluated"] = 0
            GUARDRAILS_COUNTERS["allowed"] = 0
            GUARDRAILS_COUNTERS["blocked"] = 0
            GUARDRAILS_COUNTERS["redacted"] = 0
            GUARDRAILS_COUNTERS["audited"] = 0
            GUARDRAILS_COUNTERS["bypassed_no_policy"] = 0
            GUARDRAILS_COUNTERS["by_rule"] = {}
            GUARDRAILS_COUNTERS["by_category"] = {}
            GUARDRAILS_COUNTERS["by_scope"] = {"global": 0, "user": 0, "group": 0, "none": 0}
    return get_guardrails_status_snapshot()


def get_guardrails_status_snapshot() -> Dict[str, Any]:
    cfg = load_guardrails_config()
    with _STATS_LOCK:
        counters = copy.deepcopy(GUARDRAILS_COUNTERS)
        history = list(GUARDRAILS_HISTORY[:60])
    global_enabled = bool((cfg.get("global_policy") or {}).get("enabled", False))
    active_group_count = sum(1 for p in (cfg.get("group_policies") or {}).values() if p.get("enabled"))
    active_user_count = sum(1 for p in (cfg.get("user_policies") or {}).values() if p.get("enabled"))
    return {
        "timestamp": int(time.time()),
        "precedence_mode": "global_override" if global_enabled else "delegated_user_group",
        "global_enabled": global_enabled,
        "active_group_policies": active_group_count,
        "active_user_policies": active_user_count,
        "catalog": RULE_CATALOG,
        "presets": list(PRESET_PROFILES.values()),
        "config": cfg,
        "counters": counters,
        "history": history,
    }
