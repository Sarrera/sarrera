"""
Sarrera Control Plane Operations Engine (v1.16.0)
=================================================

Zero-dependency (Python stdlib) operational state engine backing:
1. Service Accounts (M2M identities without TOTP MFA, scoped & rotatable).
2. Multi-Channel Notifications (SMTP with non-destructive verification,
   Slack/generic Webhooks with SSRF guards, and delivery audit log).
3. Global System Banners (info/warning/critical, dismissible, expiring).
4. Asynchronous CSV Reports (pending -> processing -> ready/failed).
"""

from __future__ import annotations

import csv
import hashlib
import hmac
import io
import ipaddress
import json
import logging
import os
import secrets
import smtplib
import socket
import ssl
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Callable, Dict, List, Optional, Tuple

logger = logging.getLogger("sarrera.auth.ops")

DEFAULT_OPS_DATA_FILE = os.environ.get("OPS_DATA_FILE", "/data/sarrera_ops_state.json")

ALL_SCOPES: Tuple[str, ...] = (
    "read:cluster",
    "read:quotas",
    "read:telemetry",
    "read:reports",
    "mcp:read",
    "write:nodes",
    "write:notifications",
    "write:reports",
    "mcp:write",
    "write:policies",
)

ROLE_DEFAULT_SCOPES: Dict[str, List[str]] = {
    "readonly": [
        "read:cluster",
        "read:quotas",
        "read:telemetry",
        "read:reports",
        "mcp:read",
    ],
    "operator": [
        "read:cluster",
        "read:quotas",
        "read:telemetry",
        "read:reports",
        "mcp:read",
        "write:nodes",
        "write:notifications",
        "write:reports",
        "mcp:write",
    ],
    "admin": list(ALL_SCOPES),
}

ROLE_DEFAULT_PORTALS: Dict[str, List[str]] = {
    "readonly": ["prometheus", "discovery"],
    "operator": ["prometheus", "discovery", "agents", "langfuse"],
    "admin": ["chat", "langfuse", "litellm", "ollama", "minio", "prometheus", "discovery", "agents"],
}

SUPPORTED_EVENTS: List[str] = [
    "*",
    "dlp_block",
    "dlp_redact",
    "qos_saturated",
    "quota_starved",
    "node_offline",
    "idle_vram_high",
    "agent_approval_pending",
    "nis2_incident",
    "report_ready",
    "policy_violation",
]

REPORT_TYPES: Tuple[str, ...] = (
    "token_consumption",
    "efficiency_utilization",
    "quota_fairness",
    "compliance_siem",
)

_BLOCKED_METADATA_IPS = {
    "169.254.169.254",
    "169.254.170.2",
    "100.100.100.200",
    "fd00:ec2::254",
}

_MAX_DELIVERY_LOG = 100
_MAX_REPORTS = 200
_OPS_LOCK = threading.RLock()


class OpsError(Exception):
    """Domain validation error mapped cleanly to HTTP status codes."""

    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _resolve_state_path(path: Optional[str] = None) -> str:
    candidate = path or os.environ.get("OPS_DATA_FILE", DEFAULT_OPS_DATA_FILE)
    parent = os.path.dirname(os.path.abspath(candidate))
    try:
        os.makedirs(parent, exist_ok=True)
        if os.access(parent, os.W_OK):
            return candidate
    except OSError:
        pass
    fallback = "/tmp/sarrera_ops_state.json"
    return fallback


def _reports_dir(state_path: str) -> str:
    base_dir = os.path.dirname(os.path.abspath(state_path))
    rdir = os.path.join(base_dir, "reports")
    os.makedirs(rdir, exist_ok=True)
    return rdir


def _default_state() -> Dict[str, Any]:
    return {
        "service_accounts": [],
        "notifications": {
            "smtp": {
                "enabled": False,
                "host": "",
                "port": 587,
                "auth_type": "login",
                "use_tls": True,
                "username": "",
                "password": "",
                "from_email": "sarrera@sarrera.local",
                "from_name": "Sarrera Alerts",
                "events": ["qos_saturated", "node_offline", "agent_approval_pending", "nis2_incident"],
            },
            "webhooks": [],
            "delivery_log": [],
        },
        "banners": [],
        "reports": [],
    }


def _load_state(state_path: Optional[str] = None) -> Tuple[str, Dict[str, Any]]:
    path = _resolve_state_path(state_path)
    state = _default_state()
    if os.path.exists(path):
        try:
            with open(path, "r", encoding="utf-8") as f:
                loaded = json.load(f)
            if isinstance(loaded, dict):
                if isinstance(loaded.get("service_accounts"), list):
                    state["service_accounts"] = loaded["service_accounts"]
                if isinstance(loaded.get("notifications"), dict):
                    n_in = loaded["notifications"]
                    if isinstance(n_in.get("smtp"), dict):
                        state["notifications"]["smtp"].update(n_in["smtp"])
                    if isinstance(n_in.get("webhooks"), list):
                        state["notifications"]["webhooks"] = n_in["webhooks"]
                    if isinstance(n_in.get("delivery_log"), list):
                        state["notifications"]["delivery_log"] = n_in["delivery_log"][-_MAX_DELIVERY_LOG:]
                if isinstance(loaded.get("banners"), list):
                    state["banners"] = loaded["banners"]
                if isinstance(loaded.get("reports"), list):
                    state["reports"] = loaded["reports"][-_MAX_REPORTS:]
        except Exception as exc:
            logger.warning("Failed to load ops state from %s: %s", path, exc)
    return path, state


def _save_state(path: str, state: Dict[str, Any]) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    tmp_path = f"{path}.tmp.{os.getpid()}.{threading.get_ident()}"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2)
    os.replace(tmp_path, path)


def _hash_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def _now_iso(ts: Optional[float] = None) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts if ts is not None else time.time()))


def validate_outbound_url(url: str) -> str:
    """Validates webhook URLs against SSRF (http/https only, blocks cloud metadata endpoints)."""
    cleaned = str(url or "").strip()
    if not cleaned:
        raise OpsError(400, "Webhook URL is required")
    parsed = urllib.parse.urlparse(cleaned)
    if parsed.scheme.lower() not in ("http", "https"):
        raise OpsError(400, f"Unsupported URL scheme '{parsed.scheme}'. Only http/https are allowed.")
    host = (parsed.hostname or "").strip().lower()
    if not host:
        raise OpsError(400, "Webhook URL must include a hostname")
    if host in _BLOCKED_METADATA_IPS or host.endswith(".internal.metadata"):
        raise OpsError(400, "Webhook URL targets a blocked metadata endpoint")
    try:
        ip_obj = ipaddress.ip_address(host)
        if str(ip_obj) in _BLOCKED_METADATA_IPS or ip_obj.is_link_local:
            raise OpsError(400, "Webhook URL targets a blocked link-local or metadata IP")
    except ValueError:
        pass
    return cleaned


def _public_sa(rec: Dict[str, Any]) -> Dict[str, Any]:
    now = int(time.time())
    expires_at = int(rec.get("expires_at") or 0)
    expired = bool(expires_at > 0 and expires_at <= now)
    return {
        "id": rec.get("id", ""),
        "name": rec.get("name", ""),
        "description": rec.get("description", ""),
        "role": rec.get("role", "readonly"),
        "scopes": list(rec.get("scopes") or []),
        "allowed_portals": list(rec.get("allowed_portals") or []),
        "token_prefix": rec.get("token_prefix", ""),
        "enabled": bool(rec.get("enabled", True)),
        "expired": expired,
        "created_by": rec.get("created_by", "admin"),
        "created_at": rec.get("created_at", 0),
        "created_at_iso": _now_iso(rec.get("created_at", 0)) if rec.get("created_at") else "",
        "expires_at": expires_at,
        "expires_at_iso": _now_iso(expires_at) if expires_at > 0 else "",
        "last_used_at": int(rec.get("last_used_at") or 0),
        "last_used_at_iso": _now_iso(rec["last_used_at"]) if rec.get("last_used_at") else "",
        "rotations_count": int(rec.get("rotations_count") or 0),
    }


# ==============================================================================
# 1. SERVICE ACCOUNTS (M2M IDENTITIES)
# ==============================================================================

def list_service_accounts(state_path: Optional[str] = None) -> List[Dict[str, Any]]:
    with _OPS_LOCK:
        _, state = _load_state(state_path)
        return [_public_sa(r) for r in state["service_accounts"]]


def create_service_account(
    name: str,
    description: str = "",
    role: str = "readonly",
    scopes: Optional[List[str]] = None,
    allowed_portals: Optional[List[str]] = None,
    expires_in_days: int = 90,
    actor: str = "admin",
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    clean_name = str(name or "").strip()
    if not clean_name:
        raise OpsError(400, "Service account name is required")
    clean_role = str(role or "readonly").strip().lower()
    if clean_role not in ROLE_DEFAULT_SCOPES:
        raise OpsError(400, f"Invalid role '{clean_role}'. Must be admin, operator, or readonly.")

    if isinstance(scopes, list) and scopes:
        clean_scopes = sorted({str(s).strip() for s in scopes if str(s).strip() in ALL_SCOPES})
        if not clean_scopes:
            clean_scopes = list(ROLE_DEFAULT_SCOPES[clean_role])
    else:
        clean_scopes = list(ROLE_DEFAULT_SCOPES[clean_role])

    if isinstance(allowed_portals, list) and allowed_portals:
        clean_portals = sorted({str(p).strip().lower() for p in allowed_portals if str(p).strip()})
    else:
        clean_portals = list(ROLE_DEFAULT_PORTALS[clean_role])

    days = int(expires_in_days) if expires_in_days is not None else 90
    now = int(time.time())
    expires_at = (now + days * 86400) if days > 0 else 0

    sa_id = f"sa_{secrets.token_hex(6)}"
    raw_token = f"sarrera_sa_{secrets.token_hex(24)}"
    rec = {
        "id": sa_id,
        "name": clean_name,
        "description": str(description or "").strip(),
        "role": clean_role,
        "scopes": clean_scopes,
        "allowed_portals": clean_portals,
        "token_prefix": raw_token[:18] + "...",
        "token_hash": _hash_token(raw_token),
        "enabled": True,
        "created_by": actor or "admin",
        "created_at": now,
        "expires_at": expires_at,
        "last_used_at": 0,
        "rotations_count": 0,
    }
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        state["service_accounts"].append(rec)
        _save_state(path, state)
    return {"account": _public_sa(rec), "token": raw_token}


def update_service_account(
    sa_id: str,
    patch: Dict[str, Any],
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    target_id = str(sa_id or "").strip()
    if not target_id:
        raise OpsError(400, "Service account id is required")
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        for rec in state["service_accounts"]:
            if rec.get("id") == target_id:
                if "enabled" in patch:
                    rec["enabled"] = bool(patch["enabled"])
                if "name" in patch and str(patch["name"]).strip():
                    rec["name"] = str(patch["name"]).strip()
                if "description" in patch:
                    rec["description"] = str(patch["description"] or "").strip()
                if "role" in patch:
                    new_role = str(patch["role"]).strip().lower()
                    if new_role not in ROLE_DEFAULT_SCOPES:
                        raise OpsError(400, f"Invalid role '{new_role}'")
                    rec["role"] = new_role
                if "scopes" in patch and isinstance(patch["scopes"], list):
                    rec["scopes"] = sorted({str(s).strip() for s in patch["scopes"] if str(s).strip() in ALL_SCOPES})
                if "allowed_portals" in patch and isinstance(patch["allowed_portals"], list):
                    rec["allowed_portals"] = sorted({str(p).strip().lower() for p in patch["allowed_portals"] if str(p).strip()})
                _save_state(path, state)
                return _public_sa(rec)
    raise OpsError(404, f"Service account '{target_id}' not found")


def rotate_service_account(
    sa_id: str,
    actor: str = "admin",
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    target_id = str(sa_id or "").strip()
    if not target_id:
        raise OpsError(400, "Service account id is required")
    new_token = f"sarrera_sa_{secrets.token_hex(24)}"
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        for rec in state["service_accounts"]:
            if rec.get("id") == target_id:
                rec["token_hash"] = _hash_token(new_token)
                rec["token_prefix"] = new_token[:18] + "..."
                rec["rotations_count"] = int(rec.get("rotations_count") or 0) + 1
                rec["rotated_at"] = int(time.time())
                rec["rotated_by"] = actor or "admin"
                _save_state(path, state)
                return {"account": _public_sa(rec), "token": new_token}
    raise OpsError(404, f"Service account '{target_id}' not found")


def delete_service_account(sa_id: str, state_path: Optional[str] = None) -> bool:
    target_id = str(sa_id or "").strip()
    if not target_id:
        raise OpsError(400, "Service account id is required")
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        before = len(state["service_accounts"])
        state["service_accounts"] = [r for r in state["service_accounts"] if r.get("id") != target_id]
        if len(state["service_accounts"]) == before:
            raise OpsError(404, f"Service account '{target_id}' not found")
        _save_state(path, state)
        return True


def authenticate_service_account_token(
    raw_token: str,
    state_path: Optional[str] = None,
) -> Optional[Dict[str, Any]]:
    tok = str(raw_token or "").strip()
    if not tok.startswith("sarrera_sa_"):
        return None
    candidate_hash = _hash_token(tok)
    now = int(time.time())
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        for rec in state["service_accounts"]:
            stored_hash = str(rec.get("token_hash") or "")
            if stored_hash and hmac.compare_digest(candidate_hash, stored_hash):
                if not rec.get("enabled", True):
                    return None
                expires_at = int(rec.get("expires_at") or 0)
                if expires_at > 0 and expires_at <= now:
                    return None
                rec["last_used_at"] = now
                _save_state(path, state)
                sa_role = rec.get("role", "readonly")
                return {
                    "sub": rec["id"],
                    "name": rec.get("name", rec["id"]),
                    "email": f"{rec['id']}@service.sarrera.local",
                    "role": "admin" if sa_role == "admin" else "user",
                    "sa_role": sa_role,
                    "scopes": list(rec.get("scopes") or []),
                    "allowed_portals": list(rec.get("allowed_portals") or []),
                    "auth_type": "service_account",
                    "team_id": "service-accounts",
                    "mfa": False,
                }
    return None


# ==============================================================================
# 2. NOTIFICATIONS (SMTP, SLACK / WEBHOOKS) & SYSTEM BANNERS
# ==============================================================================

def _append_delivery_log(
    state_path: Optional[str],
    channel: str,
    event_type: str,
    target: str,
    ok: bool,
    detail: str,
    status_code: int = 0,
) -> Dict[str, Any]:
    entry = {
        "id": f"dlv_{secrets.token_hex(5)}",
        "timestamp": _now_iso(),
        "channel": channel,
        "event_type": event_type,
        "target": target,
        "ok": bool(ok),
        "status_code": int(status_code or 0),
        "detail": str(detail or "")[:300],
    }
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        log = state["notifications"].setdefault("delivery_log", [])
        log.append(entry)
        state["notifications"]["delivery_log"] = log[-_MAX_DELIVERY_LOG:]
        _save_state(path, state)
    return entry


def get_notifications_config(state_path: Optional[str] = None) -> Dict[str, Any]:
    with _OPS_LOCK:
        _, state = _load_state(state_path)
        smtp_raw = dict(state["notifications"]["smtp"])
        has_password = bool(smtp_raw.pop("password", ""))
        smtp_raw["has_password"] = has_password
        return {
            "smtp": smtp_raw,
            "webhooks": list(state["notifications"]["webhooks"]),
            "delivery_log": list(reversed(state["notifications"]["delivery_log"][-_MAX_DELIVERY_LOG:])),
            "supported_events": list(SUPPORTED_EVENTS),
        }


def update_smtp_config(patch: Dict[str, Any], state_path: Optional[str] = None) -> Dict[str, Any]:
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        smtp = state["notifications"]["smtp"]
        if "enabled" in patch:
            smtp["enabled"] = bool(patch["enabled"])
        if "host" in patch:
            smtp["host"] = str(patch["host"] or "").strip()
        if "port" in patch:
            try:
                smtp["port"] = max(1, min(65535, int(patch["port"])))
            except (ValueError, TypeError):
                raise OpsError(400, "SMTP port must be an integer between 1 and 65535")
        if "auth_type" in patch:
            at = str(patch["auth_type"] or "login").strip().lower()
            if at not in ("none", "plain", "login"):
                raise OpsError(400, "auth_type must be none, plain, or login")
            smtp["auth_type"] = at
        if "use_tls" in patch:
            smtp["use_tls"] = bool(patch["use_tls"])
        if "username" in patch:
            smtp["username"] = str(patch["username"] or "").strip()
        if "password" in patch and str(patch["password"] or "") != "":
            smtp["password"] = str(patch["password"])
        if "from_email" in patch:
            smtp["from_email"] = str(patch["from_email"] or "").strip()
        if "from_name" in patch:
            smtp["from_name"] = str(patch["from_name"] or "").strip()
        if "events" in patch and isinstance(patch["events"], list):
            smtp["events"] = [str(e).strip() for e in patch["events"] if str(e).strip()]
        _save_state(path, state)
    return get_notifications_config(state_path)["smtp"]


def verify_smtp_config(
    test_recipient: str = "",
    override_cfg: Optional[Dict[str, Any]] = None,
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    """Non-destructive SMTP check: connects, EHLO, optional STARTTLS/login, and NOOP."""
    with _OPS_LOCK:
        _, state = _load_state(state_path)
        cfg = dict(state["notifications"]["smtp"])
    if isinstance(override_cfg, dict):
        for k, v in override_cfg.items():
            if k == "password" and (v is None or str(v) == ""):
                continue
            cfg[k] = v

    host = str(cfg.get("host") or "").strip()
    if not host:
        return {"ok": False, "detail": "SMTP host is not configured", "latency_ms": 0}
    try:
        ip_obj = ipaddress.ip_address(host)
        if str(ip_obj) in _BLOCKED_METADATA_IPS or ip_obj.is_link_local:
            return {"ok": False, "detail": "SMTP host targets a blocked address", "latency_ms": 0}
    except ValueError:
        pass

    port = int(cfg.get("port") or 587)
    use_tls = bool(cfg.get("use_tls", True))
    auth_type = str(cfg.get("auth_type") or "login").lower()
    username = str(cfg.get("username") or "")
    password = str(cfg.get("password") or "")
    from_email = str(cfg.get("from_email") or "sarrera@sarrera.local")

    t0 = time.monotonic()
    server: Optional[smtplib.SMTP] = None
    try:
        if port == 465:
            server = smtplib.SMTP_SSL(host, port, timeout=5, context=ssl.create_default_context())
        else:
            server = smtplib.SMTP(host, port, timeout=5)
        server.ehlo()
        if port != 465 and use_tls:
            server.starttls(context=ssl.create_default_context())
            server.ehlo()
        if auth_type in ("plain", "login") and username:
            server.login(username, password)
        code, _ = server.noop()
        detail = f"Connected to {host}:{port} (NOOP {code})"
        if test_recipient:
            server.mail(from_email)
            rcpt_code, rcpt_msg = server.rcpt(test_recipient)
            server.rset()
            detail += f"; recipient check returned {rcpt_code} {rcpt_msg.decode('utf-8', 'ignore')}"
        latency_ms = int((time.monotonic() - t0) * 1000)
        return {"ok": True, "detail": detail, "latency_ms": latency_ms}
    except (smtplib.SMTPException, socket.error, OSError, ssl.SSLError) as exc:
        latency_ms = int((time.monotonic() - t0) * 1000)
        return {"ok": False, "detail": str(exc)[:250], "latency_ms": latency_ms}
    finally:
        if server is not None:
            try:
                server.quit()
            except Exception:
                pass


def upsert_webhook(payload: Dict[str, Any], state_path: Optional[str] = None) -> Dict[str, Any]:
    name = str(payload.get("name") or "").strip()
    if not name:
        raise OpsError(400, "Webhook name is required")
    kind = str(payload.get("kind") or "webhook").strip().lower()
    if kind not in ("slack", "webhook"):
        raise OpsError(400, "Webhook kind must be 'slack' or 'webhook'")
    url = validate_outbound_url(str(payload.get("url") or ""))
    events = payload.get("events")
    if isinstance(events, list) and events:
        clean_events = [str(e).strip() for e in events if str(e).strip()]
    else:
        clean_events = ["*"]
    enabled = bool(payload.get("enabled", True))
    wh_id = str(payload.get("id") or "").strip()

    with _OPS_LOCK:
        path, state = _load_state(state_path)
        hooks = state["notifications"]["webhooks"]
        if wh_id:
            for item in hooks:
                if item.get("id") == wh_id:
                    item.update({
                        "name": name,
                        "kind": kind,
                        "url": url,
                        "events": clean_events,
                        "enabled": enabled,
                        "updated_at": int(time.time()),
                    })
                    _save_state(path, state)
                    return dict(item)
        new_item = {
            "id": wh_id or f"wh_{secrets.token_hex(5)}",
            "name": name,
            "kind": kind,
            "url": url,
            "events": clean_events,
            "enabled": enabled,
            "created_at": int(time.time()),
        }
        hooks.append(new_item)
        _save_state(path, state)
        return dict(new_item)


def delete_webhook(wh_id: str, state_path: Optional[str] = None) -> bool:
    target = str(wh_id or "").strip()
    if not target:
        raise OpsError(400, "Webhook id is required")
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        before = len(state["notifications"]["webhooks"])
        state["notifications"]["webhooks"] = [w for w in state["notifications"]["webhooks"] if w.get("id") != target]
        if len(state["notifications"]["webhooks"]) == before:
            raise OpsError(404, f"Webhook '{target}' not found")
        _save_state(path, state)
        return True


def _post_webhook_payload(
    url: str,
    kind: str,
    event_type: str,
    title: str,
    message: str,
    severity: str,
    metadata: Optional[Dict[str, Any]] = None,
) -> Tuple[bool, int, str]:
    safe_url = validate_outbound_url(url)
    if kind == "slack":
        sev_icon = {"critical": ":red_circle:", "warning": ":warning:", "high": ":warning:"}.get(severity.lower(), ":information_source:")
        body_obj: Dict[str, Any] = {
            "text": f"{sev_icon} *[Sarrera | {event_type}]* {title}\n{message}",
        }
    else:
        body_obj = {
            "source": "sarrera",
            "event_type": event_type,
            "severity": severity,
            "title": title,
            "message": message,
            "timestamp": _now_iso(),
            "metadata": metadata or {},
        }
    raw = json.dumps(body_obj).encode("utf-8")
    req = urllib.request.Request(
        safe_url,
        data=raw,
        method="POST",
        headers={"Content-Type": "application/json", "User-Agent": "Sarrera-Notifications/1.16"},
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            return (200 <= resp.status < 300), int(resp.status), f"HTTP {resp.status}"
    except urllib.error.HTTPError as exc:
        return False, int(exc.code), f"HTTP {exc.code}: {exc.reason}"
    except Exception as exc:
        return False, 0, str(exc)[:200]


def test_webhook(
    wh_id: Optional[str] = None,
    url: Optional[str] = None,
    kind: str = "webhook",
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    target_url = str(url or "").strip()
    target_kind = str(kind or "webhook").strip().lower()
    target_name = target_url
    if wh_id:
        with _OPS_LOCK:
            _, state = _load_state(state_path)
            found = next((w for w in state["notifications"]["webhooks"] if w.get("id") == wh_id), None)
        if not found:
            raise OpsError(404, f"Webhook '{wh_id}' not found")
        target_url = found["url"]
        target_kind = found.get("kind", "webhook")
        target_name = found.get("name", target_url)
    ok, code, detail = _post_webhook_payload(
        target_url,
        target_kind,
        event_type="test_notification",
        title="Sarrera Webhook Verification",
        message="This is a test notification from Sarrera Control Plane.",
        severity="info",
        metadata={"test": True},
    )
    _append_delivery_log(state_path, target_kind, "test_notification", target_name, ok, detail, code)
    return {"ok": ok, "status_code": code, "detail": detail}


def dispatch_notification(
    event_type: str,
    title: str,
    message: str,
    severity: str = "info",
    metadata: Optional[Dict[str, Any]] = None,
    sync: bool = False,
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    """Matches enabled webhooks subscribed to event_type and delivers them asynchronously (or sync for tests)."""
    with _OPS_LOCK:
        _, state = _load_state(state_path)
        hooks = [
            dict(w)
            for w in state["notifications"]["webhooks"]
            if w.get("enabled", True) and ("*" in (w.get("events") or []) or event_type in (w.get("events") or []))
        ]

    def _run() -> List[Dict[str, Any]]:
        results = []
        for hook in hooks:
            try:
                ok, code, detail = _post_webhook_payload(
                    hook["url"],
                    hook.get("kind", "webhook"),
                    event_type,
                    title,
                    message,
                    severity,
                    metadata,
                )
            except OpsError as exc:
                ok, code, detail = False, 0, exc.message
            entry = _append_delivery_log(state_path, hook.get("kind", "webhook"), event_type, hook.get("name", hook["id"]), ok, detail, code)
            results.append(entry)
        return results

    if not hooks:
        return {"queued": 0, "results": []}
    if sync:
        res = _run()
        return {"queued": len(hooks), "results": res}
    t = threading.Thread(target=_run, daemon=True)
    t.start()
    return {"queued": len(hooks)}


# ==============================================================================
# 3. GLOBAL SYSTEM BANNERS
# ==============================================================================

def list_banners(active_only: bool = False, state_path: Optional[str] = None) -> List[Dict[str, Any]]:
    now = int(time.time())
    with _OPS_LOCK:
        _, state = _load_state(state_path)
        items = list(state["banners"])
    if active_only:
        items = [
            b for b in items
            if b.get("active", True) and (int(b.get("expires_at") or 0) == 0 or int(b.get("expires_at") or 0) > now)
        ]
    return sorted(items, key=lambda x: int(x.get("created_at") or 0), reverse=True)


def upsert_banner(
    payload: Dict[str, Any],
    actor: str = "admin",
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    title = str(payload.get("title") or "").strip()
    message = str(payload.get("message") or "").strip()
    if not title and not message:
        raise OpsError(400, "Banner title or message is required")
    severity = str(payload.get("severity") or "info").strip().lower()
    if severity not in ("info", "warning", "critical"):
        severity = "info"
    dismissible = bool(payload.get("dismissible", True))
    active = bool(payload.get("active", True))
    expires_at = int(payload.get("expires_at") or 0)
    if "expires_in_hours" in payload and not expires_at:
        try:
            hrs = float(payload["expires_in_hours"] or 0)
            if hrs > 0:
                expires_at = int(time.time() + hrs * 3600)
        except (ValueError, TypeError):
            pass
    banner_id = str(payload.get("id") or "").strip()
    now = int(time.time())
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        if banner_id:
            for b in state["banners"]:
                if b.get("id") == banner_id:
                    b.update({
                        "title": title,
                        "message": message,
                        "severity": severity,
                        "dismissible": dismissible,
                        "active": active,
                        "expires_at": expires_at,
                        "updated_at": now,
                    })
                    _save_state(path, state)
                    return dict(b)
        new_banner = {
            "id": banner_id or f"bnr_{secrets.token_hex(5)}",
            "title": title,
            "message": message,
            "severity": severity,
            "dismissible": dismissible,
            "active": active,
            "created_by": actor or "admin",
            "created_at": now,
            "created_at_iso": _now_iso(now),
            "expires_at": expires_at,
            "expires_at_iso": _now_iso(expires_at) if expires_at > 0 else "",
        }
        state["banners"].append(new_banner)
        _save_state(path, state)
        return dict(new_banner)


def delete_banner(banner_id: str, state_path: Optional[str] = None) -> bool:
    target = str(banner_id or "").strip()
    if not target:
        raise OpsError(400, "Banner id is required")
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        before = len(state["banners"])
        state["banners"] = [b for b in state["banners"] if b.get("id") != target]
        if len(state["banners"]) == before:
            raise OpsError(404, f"Banner '{target}' not found")
        _save_state(path, state)
        return True


# ==============================================================================
# 4. ASYNCHRONOUS CSV REPORTS
# ==============================================================================

def _build_csv_rows(
    report_type: str,
    meta: Dict[str, Any],
    data_fetchers: Optional[Dict[str, Callable[[], Any]]] = None,
) -> Tuple[List[str], List[List[Any]]]:
    fetchers = data_fetchers or {}
    group_filter = str(meta.get("group_filter") or "").strip().lower()
    segment_by = str(meta.get("segment_by") or "group").strip().lower()

    if report_type == "token_consumption":
        headers = ["segment_type", "segment_name", "group", "input_tokens", "output_tokens", "total_tokens", "requests", "start_date", "end_date"]
        rows: List[List[Any]] = []
        raw = fetchers["token_consumption"]() if "token_consumption" in fetchers else {}
        if isinstance(raw, dict):
            users = raw.get("by_user") or raw.get("users") or []
            groups = raw.get("by_group") or raw.get("groups") or []
            if segment_by == "user" and isinstance(users, list):
                for u in users:
                    grp = str(u.get("team_id") or u.get("group") or "")
                    if group_filter and group_filter not in grp.lower():
                        continue
                    rows.append([
                        "user",
                        u.get("user_id") or u.get("name") or "",
                        grp,
                        int(u.get("input_tokens") or 0),
                        int(u.get("output_tokens") or 0),
                        int(u.get("total_tokens") or 0),
                        int(u.get("requests") or u.get("trace_count") or 0),
                        meta.get("start_date", ""),
                        meta.get("end_date", ""),
                    ])
            elif isinstance(groups, list):
                for g in groups:
                    grp = str(g.get("team_id") or g.get("group") or g.get("name") or "")
                    if group_filter and group_filter not in grp.lower():
                        continue
                    rows.append([
                        "group",
                        grp,
                        grp,
                        int(g.get("input_tokens") or 0),
                        int(g.get("output_tokens") or 0),
                        int(g.get("total_tokens") or 0),
                        int(g.get("requests") or g.get("trace_count") or 0),
                        meta.get("start_date", ""),
                        meta.get("end_date", ""),
                    ])
        if not rows:
            rows.append(["summary", "all", group_filter or "all", 0, 0, 0, 0, meta.get("start_date", ""), meta.get("end_date", "")])
        return headers, rows

    if report_type == "efficiency_utilization":
        headers = ["section", "entity", "pool_id", "metric_a", "metric_b", "classification", "recommendation"]
        rows = []
        raw = fetchers["efficiency_utilization"]() if "efficiency_utilization" in fetchers else {}
        if isinstance(raw, dict):
            for im in raw.get("idle_models") or []:
                rows.append([
                    "idle_vram_model",
                    f"{im.get('node_name','')}/{im.get('model','')}",
                    im.get("pool_id", ""),
                    f"{im.get('vram_gb', 0)} GB",
                    f"{im.get('idle_seconds', 0)}s idle",
                    "IDLE",
                    im.get("recommendation", "Unload or reduce keep_alive"),
                ])
            for rk in raw.get("org_unit_efficiency_ranking") or []:
                ent = str(rk.get("tier_id") or rk.get("name") or "")
                if group_filter and group_filter not in ent.lower():
                    continue
                rows.append([
                    "efficiency_ranking",
                    ent,
                    rk.get("pool_id", "all"),
                    f"avg={rk.get('utilization_avg_pct', 0)}%",
                    f"p95={rk.get('utilization_p95_pct', 0)}%",
                    rk.get("classification", "IDLE"),
                    f"idle_slots={rk.get('idle_slots_estimate', 0)}",
                ])
        if not rows:
            rows.append(["summary", "cluster", "all", "0 GB", "0s", "NO_DATA", "Connect discovery telemetry"])
        return headers, rows

    if report_type == "quota_fairness":
        headers = ["pool_id", "tier_id", "deserved_slots", "allocated_slots", "limit_slots", "over_quota_used", "deficit", "pending_requests", "status", "over_subscribed"]
        rows = []
        raw = fetchers["quota_fairness"]() if "quota_fairness" in fetchers else {}
        if isinstance(raw, dict):
            for pool in raw.get("pools") or []:
                pid = pool.get("pool_id", "")
                over_sub = bool(pool.get("over_subscribed", False))
                for cell in pool.get("quotas") or []:
                    tid = str(cell.get("tier_id") or "")
                    if group_filter and group_filter not in tid.lower() and group_filter not in pid.lower():
                        continue
                    rows.append([
                        pid,
                        tid,
                        cell.get("deserved_slots", 0),
                        cell.get("allocated_slots", 0),
                        cell.get("limit_slots", 0),
                        cell.get("over_quota_used", 0),
                        cell.get("deficit", 0),
                        cell.get("pending_requests", 0),
                        cell.get("status", "IDLE"),
                        over_sub,
                    ])
        if not rows:
            rows.append(["default", "all", 0, 0, 0, 0, 0, 0, "NO_DATA", False])
        return headers, rows

    # compliance_siem
    headers = ["seq", "timestamp", "event_type", "severity", "actor", "source_ip", "target", "outcome", "framework", "sha256_hash"]
    rows = []
    raw_events = fetchers["compliance_siem"]() if "compliance_siem" in fetchers else []
    if isinstance(raw_events, list):
        for ev in raw_events:
            rows.append([
                ev.get("seq", ""),
                ev.get("timestamp", ""),
                ev.get("event_type", ""),
                ev.get("severity", ""),
                ev.get("actor", ""),
                ev.get("source_ip", ""),
                ev.get("target", ""),
                ev.get("outcome", ""),
                ev.get("framework", ""),
                ev.get("hash", ""),
            ])
    if not rows:
        rows.append([0, _now_iso(), "NO_EVENTS", "INFO", "system", "", "", "EMPTY", "NIS2/DORA", ""])
    return headers, rows


def list_reports(state_path: Optional[str] = None) -> List[Dict[str, Any]]:
    with _OPS_LOCK:
        _, state = _load_state(state_path)
        items = [dict(r) for r in state["reports"]]
    return sorted(items, key=lambda x: int(x.get("created_at") or 0), reverse=True)


def create_report(
    payload: Dict[str, Any],
    actor: str = "admin",
    data_fetchers: Optional[Dict[str, Callable[[], Any]]] = None,
    sync: bool = False,
    state_path: Optional[str] = None,
) -> Dict[str, Any]:
    name = str(payload.get("name") or "").strip()
    if not name:
        raise OpsError(400, "Report name is required")
    report_type = str(payload.get("report_type") or "token_consumption").strip().lower()
    if report_type not in REPORT_TYPES:
        raise OpsError(400, f"Invalid report_type '{report_type}'. Must be one of: {', '.join(REPORT_TYPES)}")

    now = int(time.time())
    report_id = f"rpt_{secrets.token_hex(6)}"
    rec: Dict[str, Any] = {
        "id": report_id,
        "name": name,
        "description": str(payload.get("description") or "").strip(),
        "report_type": report_type,
        "status": "pending",
        "created_by": actor or "admin",
        "created_at": now,
        "created_at_iso": _now_iso(now),
        "completed_at": 0,
        "completed_at_iso": "",
        "start_date": str(payload.get("start_date") or "").strip(),
        "end_date": str(payload.get("end_date") or "").strip(),
        "group_filter": str(payload.get("group_filter") or "").strip(),
        "segment_by": str(payload.get("segment_by") or "group").strip().lower(),
        "row_count": 0,
        "size_bytes": 0,
        "error": "",
    }
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        state["reports"].append(rec)
        state["reports"] = state["reports"][-_MAX_REPORTS:]
        _save_state(path, state)

    def _update_status(updates: Dict[str, Any]) -> Dict[str, Any]:
        with _OPS_LOCK:
            p, st = _load_state(state_path)
            for r in st["reports"]:
                if r.get("id") == report_id:
                    r.update(updates)
                    _save_state(p, st)
                    return dict(r)
        return dict(rec)

    def _worker() -> Dict[str, Any]:
        _update_status({"status": "processing"})
        try:
            headers, rows = _build_csv_rows(report_type, rec, data_fetchers=data_fetchers)
            buf = io.StringIO()
            writer = csv.writer(buf)
            writer.writerow(headers)
            for row in rows:
                writer.writerow(row)
            csv_bytes = buf.getvalue().encode("utf-8")
            with _OPS_LOCK:
                p, _ = _load_state(state_path)
                out_path = os.path.join(_reports_dir(p), f"{report_id}.csv")
            with open(out_path, "wb") as f:
                f.write(csv_bytes)
            done_ts = int(time.time())
            return _update_status({
                "status": "ready",
                "completed_at": done_ts,
                "completed_at_iso": _now_iso(done_ts),
                "row_count": len(rows),
                "size_bytes": len(csv_bytes),
                "error": "",
            })
        except Exception as exc:
            logger.exception("Report generation failed (%s)", report_id)
            return _update_status({
                "status": "failed",
                "error": str(exc)[:300],
            })

    if sync:
        return _worker()
    t = threading.Thread(target=_worker, daemon=True)
    t.start()
    return dict(rec)


def read_report_csv(report_id: str, state_path: Optional[str] = None) -> Tuple[str, bytes]:
    target = str(report_id or "").strip()
    if not target:
        raise OpsError(400, "Report id is required")
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        found = next((r for r in state["reports"] if r.get("id") == target), None)
        if not found:
            raise OpsError(404, f"Report '{target}' not found")
        if found.get("status") != "ready":
            raise OpsError(409, f"Report '{target}' is not ready (status={found.get('status')})")
        csv_path = os.path.join(_reports_dir(path), f"{target}.csv")
    if not os.path.exists(csv_path):
        raise OpsError(404, f"Report file missing for '{target}'")
    with open(csv_path, "rb") as f:
        data = f.read()
    safe_name = "".join(ch if (ch.isalnum() or ch in "-_") else "_" for ch in str(found.get("name") or target))
    filename = f"sarrera-{found.get('report_type', 'report')}-{safe_name}.csv"
    return filename, data


def delete_reports(ids: List[str], state_path: Optional[str] = None) -> Dict[str, List[Any]]:
    if not isinstance(ids, list) or not ids:
        raise OpsError(400, "Provide a non-empty list of report ids")
    clean_ids = [str(i).strip() for i in ids if str(i).strip()]
    deleted: List[str] = []
    failed: List[Dict[str, str]] = []
    with _OPS_LOCK:
        path, state = _load_state(state_path)
        rdir = _reports_dir(path)
        existing_map = {r.get("id"): r for r in state["reports"]}
        keep_ids = set(existing_map.keys())
        for rid in clean_ids:
            if rid not in existing_map:
                failed.append({"id": rid, "error": "Not found"})
                continue
            csv_path = os.path.join(rdir, f"{rid}.csv")
            if os.path.exists(csv_path):
                try:
                    os.remove(csv_path)
                except OSError as exc:
                    failed.append({"id": rid, "error": str(exc)})
                    continue
            keep_ids.discard(rid)
            deleted.append(rid)
        state["reports"] = [r for r in state["reports"] if r.get("id") in keep_ids]
        _save_state(path, state)
    return {"deleted": deleted, "failed": failed}
