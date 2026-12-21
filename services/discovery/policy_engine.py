"""
Sarrera 3-Layer Governance Policy Engine (v1.16.0)
==================================================

Zero-dependency (Python stdlib) policy engine inspired by NVIDIA Run:ai's
Workload Policies model, enforcing three distinct layers cross-interface
(Open WebUI, IDEs, cURL, and Agent Substrate):

1. Rules (hard constraints — strictest wins across matching scopes).
2. Defaults (modifiable suggestions — most-specific scope wins).
3. Imposed Assets (automatically injected system prompt, MCP connectors, DLP preset).

Scopes (evaluated general -> specific):
    global  ->  group:<group_id>  ->  tier:<tier_id>  ->  user:<user_id>
"""

from __future__ import annotations

import json
import logging
import os
import secrets
import threading
import time
from typing import Any, Dict, List, Optional, Tuple

logger = logging.getLogger("sarrera.discovery.policies")

DEFAULT_POLICIES_CONFIG_FILE = os.environ.get("POLICIES_CONFIG_FILE", "/data/sarrera_policies_config.json")
_POLICY_LOCK = threading.RLock()

_SCOPE_RANK = {
    "global": 0,
    "group": 1,
    "tier": 2,
    "user": 3,
}


def _resolve_policies_path(path: Optional[str] = None) -> str:
    candidate = path or os.environ.get("POLICIES_CONFIG_FILE", DEFAULT_POLICIES_CONFIG_FILE)
    parent = os.path.dirname(os.path.abspath(candidate))
    try:
        os.makedirs(parent, exist_ok=True)
        if os.access(parent, os.W_OK):
            return candidate
    except OSError:
        pass
    return "/tmp/sarrera_policies_config.json"


def _default_policies_config() -> Dict[str, Any]:
    return {
        "enabled": True,
        "policies": [
            {
                "id": "pol_global_baseline",
                "name": "Global Sovereign Baseline",
                "description": "Default safety ceiling and EU sovereignty notice across all clients.",
                "scope": "global",
                "enabled": True,
                "rules": {
                    "max_tokens_cap": 8192,
                    "max_temperature": 1.5,
                    "forbidden_models": [],
                    "allowed_pools": [],
                    "max_agent_steps": 16,
                    "max_gpus_per_workload": None,
                    "max_vram_gb_per_workload": None,
                    "allowed_workload_images": [],
                    "workspace_idle_timeout_min": None,
                },
                "defaults": {
                    "default_model": "",
                    "default_temperature": 0.4,
                    "default_max_tokens": 2048,
                    "default_compute_profile": "",
                    "default_project": "",
                },
                "imposed_assets": {
                    "imposed_system_prompt": "",
                    "imposed_mcp_connectors": [],
                    "imposed_dlp_preset": "",
                    "imposed_workload_env": {},
                },
                "created_at": int(time.time()),
            }
        ],
    }


def load_policies_config(config_path: Optional[str] = None) -> Dict[str, Any]:
    with _POLICY_LOCK:
        path = _resolve_policies_path(config_path)
        if not os.path.exists(path):
            return _default_policies_config()
        try:
            with open(path, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict) and isinstance(data.get("policies"), list):
                return data
        except Exception as exc:
            logger.warning("Failed to load policies config from %s: %s", path, exc)
        return _default_policies_config()


def _save_policies_config(cfg: Dict[str, Any], config_path: Optional[str] = None) -> None:
    path = _resolve_policies_path(config_path)
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}.{threading.get_ident()}"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp, path)


def list_policies(config_path: Optional[str] = None) -> Dict[str, Any]:
    return load_policies_config(config_path)


def _normalize_scope(scope: str) -> str:
    raw = str(scope or "global").strip().lower()
    if raw == "global":
        return "global"
    for prefix in ("group:", "tier:", "user:"):
        if raw.startswith(prefix) and raw[len(prefix):].strip():
            return f"{prefix}{raw[len(prefix):].strip()}"
    raise ValueError(f"Invalid scope '{scope}'. Use 'global', 'group:<id>', 'tier:<id>', or 'user:<id>'.")


def _clean_str_list(val: Any) -> List[str]:
    if isinstance(val, str):
        return [x.strip() for x in val.split(",") if x.strip()]
    if isinstance(val, list):
        return [str(x).strip() for x in val if str(x).strip()]
    return []


def upsert_policy(
    payload: Dict[str, Any],
    actor: str = "admin",
    config_path: Optional[str] = None,
) -> Dict[str, Any]:
    name = str(payload.get("name") or "").strip()
    if not name:
        raise ValueError("Policy name is required")
    scope = _normalize_scope(str(payload.get("scope") or "global"))
    rules_in = payload.get("rules") if isinstance(payload.get("rules"), dict) else {}
    defaults_in = payload.get("defaults") if isinstance(payload.get("defaults"), dict) else {}
    imposed_in = payload.get("imposed_assets") if isinstance(payload.get("imposed_assets"), dict) else {}

    def _opt_int(v: Any) -> Optional[int]:
        if v is None or str(v).strip() == "":
            return None
        return max(1, int(v))

    def _opt_float(v: Any) -> Optional[float]:
        if v is None or str(v).strip() == "":
            return None
        return round(max(0.0, min(2.0, float(v))), 3)

    record: Dict[str, Any] = {
        "id": str(payload.get("id") or "").strip() or f"pol_{secrets.token_hex(5)}",
        "name": name,
        "description": str(payload.get("description") or "").strip(),
        "scope": scope,
        "enabled": bool(payload.get("enabled", True)),
        "rules": {
            "max_tokens_cap": _opt_int(rules_in.get("max_tokens_cap")),
            "max_temperature": _opt_float(rules_in.get("max_temperature")),
            "forbidden_models": _clean_str_list(rules_in.get("forbidden_models")),
            "allowed_pools": _clean_str_list(rules_in.get("allowed_pools")),
            "max_agent_steps": _opt_int(rules_in.get("max_agent_steps")),
            "max_gpus_per_workload": (round(max(0.0, float(rules_in["max_gpus_per_workload"])), 3) if rules_in.get("max_gpus_per_workload") not in (None, "") else None),
            "max_vram_gb_per_workload": (round(max(0.0, float(rules_in["max_vram_gb_per_workload"])), 2) if rules_in.get("max_vram_gb_per_workload") not in (None, "") else None),
            "allowed_workload_images": _clean_str_list(rules_in.get("allowed_workload_images")),
            "workspace_idle_timeout_min": _opt_int(rules_in.get("workspace_idle_timeout_min")),
        },
        "defaults": {
            "default_model": str(defaults_in.get("default_model") or "").strip(),
            "default_temperature": _opt_float(defaults_in.get("default_temperature")),
            "default_max_tokens": _opt_int(defaults_in.get("default_max_tokens")),
            "default_compute_profile": str(defaults_in.get("default_compute_profile") or "").strip(),
            "default_project": str(defaults_in.get("default_project") or "").strip(),
        },
        "imposed_assets": {
            "imposed_system_prompt": str(imposed_in.get("imposed_system_prompt") or "").strip(),
            "imposed_mcp_connectors": _clean_str_list(imposed_in.get("imposed_mcp_connectors")),
            "imposed_dlp_preset": str(imposed_in.get("imposed_dlp_preset") or "").strip(),
            "imposed_workload_env": ({str(k): str(v) for k, v in (imposed_in.get("imposed_workload_env") or {}).items()} if isinstance(imposed_in.get("imposed_workload_env"), dict) else {}),
        },
        "updated_by": actor or "admin",
        "updated_at": int(time.time()),
    }

    with _POLICY_LOCK:
        cfg = load_policies_config(config_path)
        if "global_enabled" in payload:
            cfg["enabled"] = bool(payload["global_enabled"])
        policies = cfg.setdefault("policies", [])
        replaced = False
        for i, p in enumerate(policies):
            if p.get("id") == record["id"]:
                record["created_at"] = p.get("created_at", record["updated_at"])
                policies[i] = record
                replaced = True
                break
        if not replaced:
            record["created_at"] = record["updated_at"]
            policies.append(record)
        _save_policies_config(cfg, config_path)
    return record


def delete_policy(policy_id: str, config_path: Optional[str] = None) -> bool:
    target = str(policy_id or "").strip()
    if not target:
        raise ValueError("policy_id is required")
    with _POLICY_LOCK:
        cfg = load_policies_config(config_path)
        before = len(cfg.get("policies") or [])
        cfg["policies"] = [p for p in (cfg.get("policies") or []) if p.get("id") != target]
        if len(cfg["policies"]) == before:
            return False
        _save_policies_config(cfg, config_path)
    return True


def _scope_rank(scope: str) -> int:
    if scope == "global":
        return _SCOPE_RANK["global"]
    prefix = scope.split(":", 1)[0]
    return _SCOPE_RANK.get(prefix, 0)


def _matches_scope(scope: str, user_id: str, group_ids: List[str], tier_id: str) -> bool:
    if scope == "global":
        return True
    if scope.startswith("group:"):
        target = scope[6:].strip().lower()
        return target in [g.lower() for g in group_ids]
    if scope.startswith("tier:"):
        return scope[5:].strip().lower() == tier_id.lower()
    if scope.startswith("user:"):
        return scope[5:].strip().lower() == user_id.lower()
    return False


def evaluate_effective_policy(
    user_id: str = "",
    group_ids: Optional[List[str]] = None,
    tier_id: str = "",
    config_path: Optional[str] = None,
) -> Dict[str, Any]:
    cfg = load_policies_config(config_path)
    u_clean = str(user_id or "").strip()
    t_clean = str(tier_id or "").strip()
    g_clean = [str(g).strip() for g in (group_ids or []) if str(g).strip()]

    if not cfg.get("enabled", True):
        return {
            "enabled": False,
            "matched_policies": [],
            "rules": {
                "max_tokens_cap": None,
                "max_temperature": None,
                "forbidden_models": [],
                "allowed_pools": [],
                "max_agent_steps": None,
                "max_gpus_per_workload": None,
                "max_vram_gb_per_workload": None,
                "allowed_workload_images": [],
                "workspace_idle_timeout_min": None,
            },
            "defaults": {
                "default_model": "",
                "default_temperature": None,
                "default_max_tokens": None,
                "default_compute_profile": "",
                "default_project": "",
            },
            "imposed_assets": {
                "imposed_system_prompt": "",
                "imposed_mcp_connectors": [],
                "imposed_dlp_preset": "",
                "imposed_workload_env": {},
            },
        }

    matched = [
        p for p in (cfg.get("policies") or [])
        if p.get("enabled", True) and _matches_scope(str(p.get("scope") or "global"), u_clean, g_clean, t_clean)
    ]
    matched.sort(key=lambda p: _scope_rank(str(p.get("scope") or "global")))

    rules_out: Dict[str, Any] = {
        "max_tokens_cap": None,
        "max_temperature": None,
        "forbidden_models": [],
        "allowed_pools": [],
        "max_agent_steps": None,
        "max_gpus_per_workload": None,
        "max_vram_gb_per_workload": None,
        "allowed_workload_images": [],
        "workspace_idle_timeout_min": None,
    }
    defaults_out: Dict[str, Any] = {
        "default_model": "",
        "default_temperature": None,
        "default_max_tokens": None,
        "default_compute_profile": "",
        "default_project": "",
    }
    imposed_prompts: List[str] = []
    imposed_mcps: List[str] = []
    imposed_dlp = ""
    imposed_wl_env: Dict[str, str] = {}
    dlp_rank = {"": 0, "audit": 1, "balanced": 2, "cloudflare_strict": 3, "strict_eu": 4, "eu_financial_strict": 4}

    forbidden_set = set()
    allowed_pools_acc: Optional[set] = None
    allowed_images_acc: Optional[set] = None

    for pol in matched:
        r = pol.get("rules") or {}
        if r.get("max_tokens_cap") is not None:
            v = int(r["max_tokens_cap"])
            rules_out["max_tokens_cap"] = v if rules_out["max_tokens_cap"] is None else min(rules_out["max_tokens_cap"], v)
        if r.get("max_temperature") is not None:
            vf = float(r["max_temperature"])
            rules_out["max_temperature"] = vf if rules_out["max_temperature"] is None else min(rules_out["max_temperature"], vf)
        if r.get("max_agent_steps") is not None:
            vs = int(r["max_agent_steps"])
            rules_out["max_agent_steps"] = vs if rules_out["max_agent_steps"] is None else min(rules_out["max_agent_steps"], vs)
        if r.get("max_gpus_per_workload") is not None:
            vg = float(r["max_gpus_per_workload"])
            rules_out["max_gpus_per_workload"] = vg if rules_out["max_gpus_per_workload"] is None else min(rules_out["max_gpus_per_workload"], vg)
        if r.get("max_vram_gb_per_workload") is not None:
            vv = float(r["max_vram_gb_per_workload"])
            rules_out["max_vram_gb_per_workload"] = vv if rules_out["max_vram_gb_per_workload"] is None else min(rules_out["max_vram_gb_per_workload"], vv)
        if r.get("workspace_idle_timeout_min") is not None:
            vt = int(r["workspace_idle_timeout_min"])
            rules_out["workspace_idle_timeout_min"] = vt if rules_out["workspace_idle_timeout_min"] is None else min(rules_out["workspace_idle_timeout_min"], vt)
        for fm in r.get("forbidden_models") or []:
            forbidden_set.add(str(fm).strip().lower())
        ap = [str(x).strip().lower() for x in (r.get("allowed_pools") or []) if str(x).strip()]
        if ap:
            allowed_pools_acc = set(ap) if allowed_pools_acc is None else allowed_pools_acc.intersection(ap)
        ai = [str(x).strip() for x in (r.get("allowed_workload_images") or []) if str(x).strip()]
        if ai:
            allowed_images_acc = set(ai) if allowed_images_acc is None else allowed_images_acc.intersection(ai)

        # Defaults: most-specific scope wins (matched is sorted general -> specific)
        d = pol.get("defaults") or {}
        if str(d.get("default_model") or "").strip():
            defaults_out["default_model"] = str(d["default_model"]).strip()
        if d.get("default_temperature") is not None:
            defaults_out["default_temperature"] = float(d["default_temperature"])
        if d.get("default_max_tokens") is not None:
            defaults_out["default_max_tokens"] = int(d["default_max_tokens"])
        if str(d.get("default_compute_profile") or "").strip():
            defaults_out["default_compute_profile"] = str(d["default_compute_profile"]).strip()
        if str(d.get("default_project") or "").strip():
            defaults_out["default_project"] = str(d["default_project"]).strip()

        # Imposed assets: union / concatenate / strictest DLP preset
        ia = pol.get("imposed_assets") or {}
        sp = str(ia.get("imposed_system_prompt") or "").strip()
        if sp and sp not in imposed_prompts:
            imposed_prompts.append(sp)
        for mcp in ia.get("imposed_mcp_connectors") or []:
            m_clean = str(mcp).strip()
            if m_clean and m_clean not in imposed_mcps:
                imposed_mcps.append(m_clean)
        dlp = str(ia.get("imposed_dlp_preset") or "").strip()
        if dlp and dlp_rank.get(dlp, 2) >= dlp_rank.get(imposed_dlp, 0):
            imposed_dlp = dlp
        if isinstance(ia.get("imposed_workload_env"), dict):
            for k, v in ia["imposed_workload_env"].items():
                imposed_wl_env[str(k)] = str(v)

    rules_out["forbidden_models"] = sorted(forbidden_set)
    rules_out["allowed_pools"] = sorted(allowed_pools_acc) if allowed_pools_acc is not None else []
    rules_out["allowed_workload_images"] = sorted(allowed_images_acc) if allowed_images_acc is not None else []

    return {
        "enabled": True,
        "matched_policies": [
            {"id": p.get("id"), "name": p.get("name"), "scope": p.get("scope")}
            for p in matched
        ],
        "rules": rules_out,
        "defaults": defaults_out,
        "imposed_assets": {
            "imposed_system_prompt": "\n\n".join(imposed_prompts),
            "imposed_mcp_connectors": imposed_mcps,
            "imposed_dlp_preset": imposed_dlp,
            "imposed_workload_env": imposed_wl_env,
        },
    }


def apply_policy_to_inference_request(
    req_body: Dict[str, Any],
    user_id: str = "",
    group_ids: Optional[List[str]] = None,
    tier_id: str = "",
    config_path: Optional[str] = None,
) -> Tuple[bool, Dict[str, Any], List[str]]:
    """
    Applies the effective 3-layer policy to an OpenAI-compatible request payload.

    Returns:
      (True, mutated_body, applied_actions)  on allow
      (False, error_dict, applied_actions)   on hard rule rejection (e.g. forbidden model)
    """
    eff = evaluate_effective_policy(user_id=user_id, group_ids=group_ids, tier_id=tier_id, config_path=config_path)
    if not eff.get("enabled") or not eff.get("matched_policies"):
        return True, req_body, []

    body = dict(req_body) if isinstance(req_body, dict) else {}
    rules = eff["rules"]
    defaults = eff["defaults"]
    imposed = eff["imposed_assets"]
    actions: List[str] = []

    # 1. Defaults (only when omitted by client)
    req_model = str(body.get("model") or "").strip()
    if (not req_model or req_model.lower() == "auto") and defaults.get("default_model"):
        body["model"] = defaults["default_model"]
        req_model = body["model"]
        actions.append(f"default_model={req_model}")

    if "temperature" not in body and defaults.get("default_temperature") is not None:
        body["temperature"] = defaults["default_temperature"]
        actions.append(f"default_temperature={body['temperature']}")

    if "max_tokens" not in body and defaults.get("default_max_tokens") is not None:
        body["max_tokens"] = defaults["default_max_tokens"]
        actions.append(f"default_max_tokens={body['max_tokens']}")

    # 2. Rules (hard constraints — cannot be overridden)
    norm_model = req_model.replace("ollama/", "").replace("openai/", "").strip().lower()
    forbidden = [m.lower() for m in (rules.get("forbidden_models") or [])]
    if norm_model and any(norm_model == fm or norm_model.startswith(fm) for fm in forbidden):
        actions.append(f"blocked_forbidden_model={req_model}")
        return False, {
            "error": {
                "message": f"Policy rule blocks access to model '{req_model}' for your scope.",
                "type": "policy_violation",
                "code": "model_forbidden_by_policy",
            }
        }, actions

    max_tok_cap = rules.get("max_tokens_cap")
    if max_tok_cap is not None and "max_tokens" in body:
        try:
            cur_tok = int(body["max_tokens"])
            if cur_tok > int(max_tok_cap):
                body["max_tokens"] = int(max_tok_cap)
                actions.append(f"clamped_max_tokens={max_tok_cap}")
        except (ValueError, TypeError):
            pass

    max_temp = rules.get("max_temperature")
    if max_temp is not None and "temperature" in body:
        try:
            cur_temp = float(body["temperature"])
            if cur_temp > float(max_temp):
                body["temperature"] = float(max_temp)
                actions.append(f"clamped_temperature={max_temp}")
        except (ValueError, TypeError):
            pass

    # 3. Imposed Assets (system prompt injection)
    imposed_sp = str(imposed.get("imposed_system_prompt") or "").strip()
    if imposed_sp and isinstance(body.get("messages"), list):
        msgs = [dict(m) if isinstance(m, dict) else m for m in body["messages"]]
        already_present = any(
            isinstance(m, dict) and m.get("role") == "system" and imposed_sp in str(m.get("content") or "")
            for m in msgs
        )
        if not already_present:
            msgs.insert(0, {"role": "system", "content": imposed_sp})
            body["messages"] = msgs
            actions.append("injected_imposed_system_prompt")

    return True, body, actions
