"""
Sarrera Smart Model Router Engine (v1.10.0)
=========================================
Zero-dependency intelligent model routing & load-balancing engine for Sarrera.
Designed to run in-process inside `services/discovery` with sub-millisecond
heuristic classification and optional local Mini-LLM fallback for ambiguous
prompts.

Routing Modes:
  - `auto_only` (Mode A): Route only when the client requests the virtual model
    `sarrera-auto` (or omits model / passes `auto`). Explicit models pass through.
  - `override` (Mode B): Force smart model selection on all requests (except
    configured `bypass_models`), overriding the client's requested model.
  - `load_balance_only` (Mode C): Skip prompt/intent classification and balance
    across the healthiest, least-busy (and VRAM-warmest) eligible models.
"""

import copy
import json
import os
import re
import secrets
import threading
import time
import unicodedata
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

# ==============================================================================
# PERSISTENCE & RUNTIME STATE
# ==============================================================================
_DEFAULT_DATA_DIR = "/data" if os.path.isdir("/data") and os.access("/data", os.W_OK) else "/tmp"
ROUTER_CONFIG_FILE = os.environ.get(
    "ROUTER_CONFIG_FILE",
    os.path.join(_DEFAULT_DATA_DIR, "sarrera_router_config.json"),
)

_CONFIG_LOCK = threading.RLock()
_STATS_LOCK = threading.Lock()
_RR_LOCK = threading.Lock()
_RR_COUNTER = 0
_AFFINITY_LOCK = threading.Lock()
_SESSION_AFFINITY: Dict[str, Dict[str, Any]] = {}

ROUTER_HISTORY: List[Dict[str, Any]] = []  # Ring buffer (last 100 decisions)
ROUTER_COUNTERS: Dict[str, Any] = {
    "total_evaluated": 0,
    "routed": 0,
    "load_balanced": 0,
    "passthrough": 0,
    "heuristic_hits": 0,
    "llm_classifier_hits": 0,
    "llm_classifier_fallbacks": 0,
    "kv_sticky_hits": 0,
    "total_latency_ms": 0.0,
    "by_category": {},
    "by_selected_model": {},
    "by_mode": {},
    "by_tier": {},
}

TIER_RANK = {
    "tier-basic": 1,
    "tier-standard": 2,
    "tier-premium": 3,
}

ROUTING_MODES = ("auto_only", "override", "load_balance_only")
STRATEGIES = ("balanced", "quality_first", "cost_speed", "vram_warm")

# ==============================================================================
# TASK CATEGORIES CATALOG
# ==============================================================================
TASK_CATEGORIES: List[Dict[str, Any]] = [
    {
        "id": "vision_multimodal",
        "name": "Visión & Multimodal",
        "description": "Peticiones con imágenes adjuntas, capturas de pantalla, OCR o contenido visual.",
        "icon": "image",
        "default_preferred_model": "premium-reasoning",
        "default_fallback_model": "basic-coder",
    },
    {
        "id": "tool_calling",
        "name": "Tool Calling & Agentes",
        "description": "Invocación estructurada de funciones/herramientas JSON (Cline, Roo Code, agentes).",
        "icon": "build",
        "default_preferred_model": "premium-coder",
        "default_fallback_model": "basic-coder",
    },
    {
        "id": "coding_complex",
        "name": "Código Complejo & Refactor",
        "description": "Arquitectura software, debugging multiarchivo, SQL avanzado, Kubernetes/Terraform o código extenso.",
        "icon": "code",
        "default_preferred_model": "premium-coder",
        "default_fallback_model": "basic-coder",
    },
    {
        "id": "reasoning_math",
        "name": "Razonamiento & Análisis Profundo",
        "description": "Deducción lógica paso a paso, matemáticas, auditoría, diseño de sistemas o comparativas complejas.",
        "icon": "psychology",
        "default_preferred_model": "premium-reasoning",
        "default_fallback_model": "premium-coder",
    },
    {
        "id": "coding_simple",
        "name": "Código Rápido & Snippets",
        "description": "Funciones cortas, expresiones regulares, comandos CLI o dudas puntuales de sintaxis.",
        "icon": "terminal",
        "default_preferred_model": "basic-coder",
        "default_fallback_model": "premium-coder",
    },
    {
        "id": "long_context",
        "name": "Contexto Largo & Documentos",
        "description": "Análisis de logs extensos, documentos largos, transcripciones o historiales amplios.",
        "icon": "article",
        "default_preferred_model": "premium-coder",
        "default_fallback_model": "basic-coder",
    },
    {
        "id": "general_chat",
        "name": "Chat General & Resúmenes",
        "description": "Preguntas generales, redacción de correos, traducción o conversación cotidiana de baja latencia.",
        "icon": "chat",
        "default_preferred_model": "basic-coder",
        "default_fallback_model": "premium-reasoning",
    },
]

TASK_CATEGORY_MAP: Dict[str, Dict[str, Any]] = {c["id"]: c for c in TASK_CATEGORIES}

# ==============================================================================
# ONE-CLICK PRESET PROFILES
# ==============================================================================
ROUTER_PRESETS: Dict[str, Dict[str, Any]] = {
    "balanced_enterprise": {
        "id": "balanced_enterprise",
        "name": "Equilibrado Enterprise (Recomendado)",
        "description": "Enruta peticiones `sarrera-auto` equilibrando calidad por categoría, nodos libres y VRAM caliente.",
        "patch": {
            "enabled": True,
            "routing_mode": "auto_only",
            "strategy": "balanced",
            "notify_client_on_route": True,
            "include_details_in_banner": True,
            "inject_langfuse_metadata": True,
            "llm_classifier": {"enabled": False},
        },
    },
    "quality_max": {
        "id": "quality_max",
        "name": "Máxima Calidad (Override Global)",
        "description": "Evalúa todas las peticiones y prioriza los modelos más capaces para cada tipo de tarea.",
        "patch": {
            "enabled": True,
            "routing_mode": "override",
            "strategy": "quality_first",
            "notify_client_on_route": True,
            "include_details_in_banner": True,
            "inject_langfuse_metadata": True,
        },
    },
    "cost_saver_vram": {
        "id": "cost_saver_vram",
        "name": "Ahorro & VRAM Caliente",
        "description": "Prioriza modelos ya cargados en VRAM y de menor coste/latencia evitando descargas en frío.",
        "patch": {
            "enabled": True,
            "routing_mode": "auto_only",
            "strategy": "vram_warm",
            "notify_client_on_route": True,
            "include_details_in_banner": True,
        },
    },
    "load_balance_pure": {
        "id": "load_balance_pure",
        "name": "Solo Balanceo de Carga (Modo C)",
        "description": "Omite el análisis de prompt y reparte las peticiones entre los nodos sanos con más slots libres.",
        "patch": {
            "enabled": True,
            "routing_mode": "load_balance_only",
            "lb_scope": "all",
            "strategy": "balanced",
            "notify_client_on_route": True,
            "include_details_in_banner": True,
        },
    },
}


# ==============================================================================
# CONFIGURATION HELPERS
# ==============================================================================
def build_default_router_config() -> Dict[str, Any]:
    category_rules = {}
    for cat in TASK_CATEGORIES:
        category_rules[cat["id"]] = {
            "enabled": True,
            "preferred_model": cat["default_preferred_model"],
            "fallback_model": cat["default_fallback_model"],
        }

    return {
        "enabled": True,
        "virtual_model_id": "sarrera-auto",
        "expose_virtual_model": True,
        "routing_mode": "auto_only",  # auto_only | override | load_balance_only
        "lb_scope": "all",  # all | auto_only (when routing_mode == load_balance_only)
        "strategy": "balanced",  # balanced | quality_first | cost_speed | vram_warm
        "default_fallback_model": "basic-coder",
        "bypass_models": [],
        "respect_tier_limits": True,
        "respect_allowed_models": True,
        "long_context_token_threshold": 3000,
        "notify_client_on_route": True,
        "include_details_in_banner": True,
        "inject_langfuse_metadata": True,
        "kv_sticky_routing": True,
        "kv_sticky_ttl_sec": 300,
        "kv_sticky_boost": 0.25,
        "llm_classifier": {
            "enabled": False,
            "endpoint_mode": "litellm",  # litellm | ollama
            "model": "basic-coder",
            "ollama_api_base": "",
            "confidence_threshold": 0.72,
            "timeout_sec": 2.5,
        },
        "category_rules": category_rules,
        "model_profiles": {},
        "updated_at": int(time.time()),
    }


def _deep_merge_dict(base: Dict[str, Any], patch: Dict[str, Any]) -> Dict[str, Any]:
    out = copy.deepcopy(base)
    for k, v in (patch or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = _deep_merge_dict(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def _normalize_config(cfg: Dict[str, Any]) -> Dict[str, Any]:
    defaults = build_default_router_config()
    merged = _deep_merge_dict(defaults, cfg or {})

    if merged.get("routing_mode") not in ROUTING_MODES:
        merged["routing_mode"] = "auto_only"
    if merged.get("lb_scope") not in ("all", "auto_only"):
        merged["lb_scope"] = "all"
    if merged.get("strategy") not in STRATEGIES:
        merged["strategy"] = "balanced"

    vm = str(merged.get("virtual_model_id") or "sarrera-auto").strip()
    merged["virtual_model_id"] = vm or "sarrera-auto"

    bypass = merged.get("bypass_models")
    if isinstance(bypass, list):
        merged["bypass_models"] = [str(m).strip() for m in bypass if str(m).strip()]
    else:
        merged["bypass_models"] = []

    try:
        merged["long_context_token_threshold"] = max(256, int(merged.get("long_context_token_threshold", 3000)))
    except Exception:
        merged["long_context_token_threshold"] = 3000

    llm_cfg = merged.get("llm_classifier") or {}
    if llm_cfg.get("endpoint_mode") not in ("litellm", "ollama"):
        llm_cfg["endpoint_mode"] = "litellm"
    try:
        llm_cfg["confidence_threshold"] = min(0.99, max(0.1, float(llm_cfg.get("confidence_threshold", 0.72))))
    except Exception:
        llm_cfg["confidence_threshold"] = 0.72
    try:
        llm_cfg["timeout_sec"] = min(15.0, max(0.3, float(llm_cfg.get("timeout_sec", 2.5))))
    except Exception:
        llm_cfg["timeout_sec"] = 2.5
    merged["llm_classifier"] = llm_cfg
    merged["kv_sticky_routing"] = bool(merged.get("kv_sticky_routing", True))
    try:
        merged["kv_sticky_ttl_sec"] = max(10, min(3600, int(merged.get("kv_sticky_ttl_sec", 300))))
    except Exception:
        merged["kv_sticky_ttl_sec"] = 300
    try:
        merged["kv_sticky_boost"] = round(max(0.0, min(0.6, float(merged.get("kv_sticky_boost", 0.25)))), 3)
    except Exception:
        merged["kv_sticky_boost"] = 0.25

    return merged


def load_router_config() -> Dict[str, Any]:
    with _CONFIG_LOCK:
        if not os.path.exists(ROUTER_CONFIG_FILE):
            return build_default_router_config()
        try:
            with open(ROUTER_CONFIG_FILE, "r", encoding="utf-8") as f:
                raw = json.load(f)
                if isinstance(raw, dict):
                    return _normalize_config(raw)
        except Exception:
            pass
        return build_default_router_config()


def save_router_config(patch: Dict[str, Any]) -> Dict[str, Any]:
    with _CONFIG_LOCK:
        current = load_router_config()
        merged = _normalize_config(_deep_merge_dict(current, patch or {}))
        merged["updated_at"] = int(time.time())
        parent = os.path.dirname(ROUTER_CONFIG_FILE)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(ROUTER_CONFIG_FILE, "w", encoding="utf-8") as f:
            json.dump(merged, f, indent=2, ensure_ascii=False)
        return merged


def apply_router_preset(preset_id: str) -> Dict[str, Any]:
    preset = ROUTER_PRESETS.get(preset_id)
    if not preset:
        raise ValueError(f"Unknown router preset '{preset_id}'")
    return save_router_config(preset["patch"])


def clear_router_history(reset_counters: bool = False) -> Dict[str, Any]:
    with _AFFINITY_LOCK:
        _SESSION_AFFINITY.clear()
    with _STATS_LOCK:
        ROUTER_HISTORY.clear()
        if reset_counters:
            ROUTER_COUNTERS["total_evaluated"] = 0
            ROUTER_COUNTERS["routed"] = 0
            ROUTER_COUNTERS["load_balanced"] = 0
            ROUTER_COUNTERS["passthrough"] = 0
            ROUTER_COUNTERS["heuristic_hits"] = 0
            ROUTER_COUNTERS["llm_classifier_hits"] = 0
            ROUTER_COUNTERS["llm_classifier_fallbacks"] = 0
            ROUTER_COUNTERS["kv_sticky_hits"] = 0
            ROUTER_COUNTERS["total_latency_ms"] = 0.0
            ROUTER_COUNTERS["by_category"] = {}
            ROUTER_COUNTERS["by_selected_model"] = {}
            ROUTER_COUNTERS["by_mode"] = {}
            ROUTER_COUNTERS["by_tier"] = {}
    return get_router_status_snapshot()


# ==============================================================================
# MODEL CAPABILITY PROFILES
# ==============================================================================
def infer_model_profile(
    model_name: str,
    backend_model: str = "",
    litellm_params: Optional[Dict[str, Any]] = None,
    custom_overrides: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """
    Infers realistic capability scores (0.0-1.0), minimum tier, cost tier (1-3),
    and speed score from model aliases and backend names, then merges admin overrides.
    """
    combined = f"{model_name} {backend_model}".lower()

    caps = {
        "vision_multimodal": 0.15,
        "tool_calling": 0.55,
        "coding_complex": 0.55,
        "reasoning_math": 0.50,
        "coding_simple": 0.75,
        "long_context": 0.55,
        "general_chat": 0.75,
    }
    min_tier = "tier-basic"
    cost_tier = 1
    speed_score = 0.80

    # Size & tier hints
    is_large = any(tok in combined for tok in ("32b", "34b", "70b", "72b", "405b", "premium", "opus", "pro"))
    is_medium = any(tok in combined for tok in ("14b", "13b", "22b", "24b", "standard", "sonnet"))
    is_small = any(tok in combined for tok in ("7b", "8b", "3b", "1b", "mini", "flash", "haiku", "basic", "nano"))

    if is_large:
        min_tier = "tier-premium"
        cost_tier = 3
        speed_score = 0.42
        caps["long_context"] = 0.86
        caps["coding_complex"] = 0.82
        caps["reasoning_math"] = 0.80
        caps["tool_calling"] = 0.82
        caps["general_chat"] = 0.72
    elif is_medium:
        min_tier = "tier-standard"
        cost_tier = 2
        speed_score = 0.65
        caps["long_context"] = 0.75
        caps["coding_complex"] = 0.72
        caps["reasoning_math"] = 0.74
        caps["tool_calling"] = 0.75
    elif is_small:
        min_tier = "tier-basic"
        cost_tier = 1
        speed_score = 0.92
        caps["coding_simple"] = 0.88
        caps["general_chat"] = 0.90

    # Specialization hints
    if any(tok in combined for tok in ("coder", "codellama", "starcoder", "codestral", "deepseek-coder")):
        caps["coding_complex"] = max(caps["coding_complex"], 0.96 if is_large else 0.74)
        caps["coding_simple"] = max(caps["coding_simple"], 0.94)
        caps["tool_calling"] = max(caps["tool_calling"], 0.88 if is_large else 0.68)
        if not is_large:
            caps["reasoning_math"] = min(caps["reasoning_math"], 0.55)

    if any(tok in combined for tok in ("r1", "reason", "qwq", "o1", "o3", "think")):
        caps["reasoning_math"] = 0.97 if (is_large or is_medium) else 0.84
        caps["coding_complex"] = max(caps["coding_complex"], 0.80)
        caps["general_chat"] = min(caps["general_chat"], 0.62)
        speed_score = min(speed_score, 0.50)

    if any(tok in combined for tok in ("vision", "llava", "-vl", "vl:", "pixtral", "4o", "gemini")):
        caps["vision_multimodal"] = 0.96
        caps["general_chat"] = max(caps["general_chat"], 0.82)

    # Known Sarrera canonical aliases
    m_low = model_name.lower()
    if m_low == "premium-coder":
        min_tier = "tier-premium"
        cost_tier = 3
        speed_score = 0.45
        caps.update({
            "coding_complex": 0.98,
            "tool_calling": 0.94,
            "long_context": 0.90,
            "coding_simple": 0.88,
            "reasoning_math": 0.78,
            "general_chat": 0.68,
            "vision_multimodal": 0.15,
        })
    elif m_low == "premium-reasoning":
        min_tier = "tier-premium"
        cost_tier = 3
        speed_score = 0.48
        caps.update({
            "reasoning_math": 0.98,
            "coding_complex": 0.82,
            "long_context": 0.85,
            "tool_calling": 0.75,
            "coding_simple": 0.70,
            "general_chat": 0.65,
            "vision_multimodal": 0.25,
        })
    elif m_low == "basic-coder":
        min_tier = "tier-basic"
        cost_tier = 1
        speed_score = 0.94
        caps.update({
            "coding_simple": 0.94,
            "general_chat": 0.92,
            "tool_calling": 0.70,
            "coding_complex": 0.60,
            "reasoning_math": 0.50,
            "long_context": 0.55,
            "vision_multimodal": 0.10,
        })

    # Apply explicit overrides if present
    profile = {
        "model_name": model_name,
        "backend_model": backend_model or model_name,
        "enabled": True,
        "min_tier": min_tier,
        "cost_tier": cost_tier,
        "speed_score": round(speed_score, 2),
        "capabilities": {k: round(float(v), 2) for k, v in caps.items()},
    }
    if isinstance(custom_overrides, dict):
        if "enabled" in custom_overrides:
            profile["enabled"] = bool(custom_overrides["enabled"])
        if custom_overrides.get("min_tier") in TIER_RANK:
            profile["min_tier"] = custom_overrides["min_tier"]
        if "cost_tier" in custom_overrides:
            try:
                profile["cost_tier"] = min(3, max(1, int(custom_overrides["cost_tier"])))
            except Exception:
                pass
        if "speed_score" in custom_overrides:
            try:
                profile["speed_score"] = round(min(1.0, max(0.05, float(custom_overrides["speed_score"]))), 2)
            except Exception:
                pass
        if isinstance(custom_overrides.get("capabilities"), dict):
            for ck, cv in custom_overrides["capabilities"].items():
                if ck in profile["capabilities"]:
                    try:
                        profile["capabilities"][ck] = round(min(1.0, max(0.0, float(cv))), 2)
                    except Exception:
                        pass

    return profile


# ==============================================================================
# HYBRID CLASSIFIER (HEURISTIC + OPTIONAL MINI-LLM)
# ==============================================================================
_RE_CODE_FENCE = re.compile(r"```[\s\S]*?```", re.MULTILINE)
_RE_CODE_TOKENS = re.compile(
    r"\b(def |class |function |const |let |var |import |from |async |await |SELECT |INSERT |UPDATE |DELETE |CREATE TABLE|"
    r"kubectl |terraform |docker |dockerfile|kubernetes|pytest|unittest|traceback|stack trace|exception|segfault|"
    r"interface |struct |impl |fn |pub fn|widget|riverpod|flutter|fastapi|pydantic)\b",
    re.IGNORECASE,
)
_RE_COMPLEX_CODE = re.compile(
    r"\b(refactor|refactoriza|arquitectura|architecture|microservicio|microservice|concurrencia|concurrency|"
    r"race condition|deadlock|optimiza|optimize|sql query|join |migration|migraci[oó]n|kubernetes|helm|"
    r"ci/cd|pipeline|debug|depura|stack\s*trace|memory leak|algoritmo|algorithm|unit test|test suite|"
    r"security audit|vulnerabilidad|vulnerability|regex)\b",
    re.IGNORECASE,
)
_RE_REASONING_MATH = re.compile(
    r"\b(demuestra|prove|proof|teorema|theorem|ecuaci[oó]n|equation|integral|derivada|matriz|matrix|"
    r"probabilidad|probability|estad[ií]stica|statistics|paso a paso|step by step|step-by-step|"
    r"analiza en profundidad|deep analysis|compara|trade-?offs?|pros y contras|pros and cons|"
    r"estrategia|strategy|diseña un sistema|system design|razona|reasoning|l[oó]gica|logic|paradoja|calcula|calculate)\b",
    re.IGNORECASE,
)
_RE_SIMPLE_CODE = re.compile(
    r"\b(snippet|ejemplo corto|short example|one-liner|comando|command|bash|curl|jq|sed|awk|grep|"
    r"sintaxis|syntax|c[oó]mo se hace|how do i|convertir|format|json|yaml)\b",
    re.IGNORECASE,
)


def _extract_prompt_and_features(body: Dict[str, Any]) -> Tuple[str, bool, bool, int]:
    """Extracts combined text, has_image flag, has_tools flag, and message count."""
    has_image = False
    has_tools = bool(body.get("tools") or body.get("functions"))
    chunks: List[str] = []
    msg_count = 0

    if isinstance(body.get("messages"), list):
        msg_count = len(body["messages"])
        for msg in body["messages"]:
            if not isinstance(msg, dict):
                continue
            content = msg.get("content")
            if isinstance(content, str):
                chunks.append(content)
            elif isinstance(content, list):
                for part in content:
                    if not isinstance(part, dict):
                        continue
                    ptype = str(part.get("type") or "").lower()
                    if ptype in ("image_url", "input_image", "image") or "image_url" in part:
                        has_image = True
                    txt = part.get("text")
                    if isinstance(txt, str):
                        chunks.append(txt)
            if msg.get("tool_calls") or msg.get("function_call"):
                has_tools = True
    elif isinstance(body.get("prompt"), str):
        msg_count = 1
        chunks.append(body["prompt"])
    elif isinstance(body.get("input"), str):
        msg_count = 1
        chunks.append(body["input"])

    full_text = "\n".join(chunks).strip()
    if not has_image and ("data:image/" in full_text.lower()):
        has_image = True

    return full_text, has_image, has_tools, msg_count


def classify_heuristic(body: Dict[str, Any], long_context_threshold: int = 3000) -> Dict[str, Any]:
    """Sub-millisecond deterministic prompt classifier."""
    t0 = time.perf_counter()
    full_text, has_image, has_tools, msg_count = _extract_prompt_and_features(body)
    char_count = len(full_text)
    est_tokens = max(1, char_count // 4) if char_count > 0 else 0

    signals: List[str] = []

    if has_image:
        cat = "vision_multimodal"
        confidence = 0.98
        signals.append("image_attachment")
    elif has_tools:
        cat = "tool_calling"
        confidence = 0.95
        signals.append("tools_schema_present")
    else:
        fences = len(_RE_CODE_FENCE.findall(full_text))
        code_hits = len(_RE_CODE_TOKENS.findall(full_text))
        complex_hits = len(_RE_COMPLEX_CODE.findall(full_text))
        reason_hits = len(_RE_REASONING_MATH.findall(full_text))
        simple_hits = len(_RE_SIMPLE_CODE.findall(full_text))

        code_score = fences * 2.0 + min(code_hits, 6) * 0.7 + min(complex_hits, 4) * 1.3
        reason_score = min(reason_hits, 5) * 1.4
        simple_score = min(simple_hits, 4) * 1.0

        if est_tokens >= long_context_threshold and code_score < 2.5:
            cat = "long_context"
            confidence = min(0.95, 0.78 + (est_tokens / float(max(1, long_context_threshold * 3))) * 0.15)
            signals.append(f"tokens~{est_tokens}>={long_context_threshold}")
        elif code_score >= 2.6 or (code_score >= 1.4 and complex_hits >= 1) or char_count > 700 and code_score >= 1.5:
            cat = "coding_complex"
            confidence = min(0.96, 0.68 + code_score * 0.06)
            if fences:
                signals.append(f"code_blocks={fences}")
            if code_hits:
                signals.append(f"code_tokens={code_hits}")
            if complex_hits:
                signals.append(f"complex_kw={complex_hits}")
        elif reason_score >= 1.4 and reason_score >= code_score:
            cat = "reasoning_math"
            confidence = min(0.95, 0.68 + reason_score * 0.08)
            signals.append(f"reasoning_kw={reason_hits}")
        elif code_score >= 0.7 or simple_score >= 1.0:
            cat = "coding_simple"
            confidence = min(0.88, 0.64 + (code_score + simple_score) * 0.07)
            signals.append("short_code_or_cli")
        elif est_tokens >= long_context_threshold:
            cat = "long_context"
            confidence = 0.80
            signals.append(f"tokens~{est_tokens}>={long_context_threshold}")
        else:
            cat = "general_chat"
            # Short clear greetings/questions get solid confidence; ambiguous mid-length prompts get lower confidence
            # so optional Mini-LLM classifier can refine them when enabled.
            if char_count <= 140 and msg_count <= 2:
                confidence = 0.82
                signals.append("short_general_prompt")
            else:
                confidence = 0.58
                signals.append("ambiguous_general_prompt")

    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
    meta = TASK_CATEGORY_MAP[cat]
    return {
        "category": cat,
        "category_label": meta["name"],
        "confidence": round(confidence, 2),
        "signals": signals,
        "estimated_tokens": est_tokens,
        "classifier": "heuristic",
        "latency_ms": elapsed_ms,
    }


def classify_with_mini_llm(
    prompt_excerpt: str,
    llm_cfg: Dict[str, Any],
    litellm_host: str = "http://litellm:4000",
    litellm_key: str = "",
) -> Tuple[Optional[Dict[str, Any]], str]:
    """
    Calls a lightweight local Mini-LLM (via LiteLLM or direct Ollama) with strict
    timeout to disambiguate low-confidence prompts. Returns (result_dict, error_str).
    """
    valid_ids = ", ".join(c["id"] for c in TASK_CATEGORIES)
    system_prompt = (
        "You are an ultra-fast AI request intent classifier. "
        f"Classify the user prompt into EXACTLY ONE category from: [{valid_ids}]. "
        'Reply ONLY with valid JSON: {"category": "<id>", "confidence": 0.90, "reason": "<short reason>"}.'
    )
    user_excerpt = (prompt_excerpt or "")[:1200]
    timeout_sec = float(llm_cfg.get("timeout_sec", 2.5))
    endpoint_mode = str(llm_cfg.get("endpoint_mode") or "litellm").strip()
    model = str(llm_cfg.get("model") or "basic-coder").strip()

    t0 = time.perf_counter()
    try:
        if endpoint_mode == "ollama":
            base = str(llm_cfg.get("ollama_api_base") or "").strip().rstrip("/")
            if not base:
                return None, "missing_ollama_api_base"
            if not base.startswith("http"):
                base = f"http://{base}"
            url = f"{base}/api/generate"
            payload = json.dumps({
                "model": model,
                "prompt": f"{system_prompt}\n\nUser prompt:\n{user_excerpt}",
                "stream": False,
                "format": "json",
                "options": {"temperature": 0.0, "num_predict": 96},
            }).encode("utf-8")
            req = urllib.request.Request(url, data=payload, method="POST")
            req.add_header("Content-Type", "application/json")
        else:
            url = f"{litellm_host.rstrip('/')}/v1/chat/completions"
            payload = json.dumps({
                "model": model,
                "messages": [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": user_excerpt},
                ],
                "temperature": 0.0,
                "max_tokens": 96,
                "stream": False,
            }).encode("utf-8")
            req = urllib.request.Request(url, data=payload, method="POST")
            req.add_header("Content-Type", "application/json")
            if litellm_key:
                req.add_header("Authorization", f"Bearer {litellm_key}")

        with urllib.request.urlopen(req, timeout=timeout_sec) as resp:
            raw = json.loads(resp.read().decode("utf-8") or "{}")

        if endpoint_mode == "ollama":
            content = str(raw.get("response") or "")
        else:
            choices = raw.get("choices") or []
            content = str(((choices[0] or {}).get("message") or {}).get("content") or "") if choices else ""

        # Extract JSON block defensively
        m = re.search(r"\{[\s\S]*?\}", content)
        if not m:
            return None, "invalid_json_output"
        parsed = json.loads(m.group(0))
        cat = str(parsed.get("category") or "").strip()
        if cat not in TASK_CATEGORY_MAP:
            return None, f"unknown_category:{cat}"

        conf = min(0.99, max(0.50, float(parsed.get("confidence", 0.85))))
        elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
        return {
            "category": cat,
            "category_label": TASK_CATEGORY_MAP[cat]["name"],
            "confidence": round(conf, 2),
            "reason": str(parsed.get("reason") or "mini-llm"),
            "classifier": "hybrid_llm",
            "latency_ms": elapsed_ms,
        }, ""
    except Exception as e:
        return None, str(e)


# ==============================================================================
# CANDIDATE DISCOVERY & SCORING
# ==============================================================================
def _build_model_entries(
    litellm_models: Optional[List[Dict[str, Any]]],
    cfg: Dict[str, Any],
) -> Dict[str, Dict[str, Any]]:
    """Aggregates unique logical model_names from LiteLLM routes and configured profiles."""
    models: Dict[str, Dict[str, Any]] = {}
    custom_profiles = cfg.get("model_profiles") or {}

    for item in (litellm_models or []):
        m_name = str(item.get("model_name") or "").strip()
        if not m_name:
            continue
        params = item.get("litellm_params") or {}
        backend = str(params.get("model") or "").strip()
        entry = models.setdefault(m_name, {
            "model_name": m_name,
            "backend_models": [],
            "route_count": 0,
            "litellm_params": params,
        })
        entry["route_count"] += 1
        if backend and backend not in entry["backend_models"]:
            entry["backend_models"].append(backend)

    # Fallback defaults when LiteLLM inventory is empty (e.g. cold boot or offline test)
    if not models:
        for fallback_name, backend in (
            ("premium-coder", "ollama/qwen2.5-coder:32b"),
            ("premium-reasoning", "ollama/deepseek-r1:14b"),
            ("basic-coder", "ollama/qwen2.5-coder:7b"),
        ):
            models[fallback_name] = {
                "model_name": fallback_name,
                "backend_models": [backend],
                "route_count": 1,
                "litellm_params": {},
            }

    # Include any custom-configured model profiles not yet in models
    for p_name in custom_profiles.keys():
        if p_name not in models:
            models[p_name] = {
                "model_name": p_name,
                "backend_models": [p_name],
                "route_count": 0,
                "litellm_params": {},
            }

    enriched: Dict[str, Dict[str, Any]] = {}
    for m_name, raw in models.items():
        backend = raw["backend_models"][0] if raw["backend_models"] else m_name
        prof = infer_model_profile(
            m_name,
            backend_model=backend,
            litellm_params=raw.get("litellm_params"),
            custom_overrides=custom_profiles.get(m_name),
        )
        prof["backend_models"] = raw["backend_models"]
        prof["route_count"] = raw["route_count"]
        enriched[m_name] = prof

    return enriched


def _compute_live_model_telemetry(
    model_name: str,
    backend_models: List[str],
    inv_hosts: List[Dict[str, Any]],
    active_requests: List[Dict[str, Any]],
    qos_config: Optional[Dict[str, Any]],
) -> Dict[str, Any]:
    """Computes live node health, free QoS slots, and VRAM warm status for a model."""
    node_limits = (qos_config or {}).get("node_limits") or {}
    default_slots = int((qos_config or {}).get("default_node_max_slots", 2))

    # Normalized backend names (strip 'ollama/')
    norm_backends = set()
    for b in backend_models:
        norm_backends.add(b)
        if "/" in b:
            norm_backends.add(b.split("/", 1)[1])

    matching_hosts = []
    for h in (inv_hosts or []):
        routes = h.get("litellm_routes") or []
        installed = set(h.get("models") or [])
        has_route = any(r.get("model_name") == model_name for r in routes)
        has_installed = bool(norm_backends & installed)
        if has_route or has_installed:
            matching_hosts.append(h)

    if not inv_hosts:
        return {
            "reachable_nodes": 1,
            "total_nodes": 1,
            "free_slots": default_slots,
            "max_slots": default_slots,
            "utilization_pct": 0.0,
            "is_vram_warm": False,
            "best_node_name": "cluster-default",
            "healthy": True,
        }

    if not matching_hosts:
        # Check if any reachable worker exists at all
        reachable_all = [h for h in inv_hosts if h.get("reachable")]
        return {
            "reachable_nodes": len(reachable_all),
            "total_nodes": len(inv_hosts),
            "free_slots": len(reachable_all),
            "max_slots": max(1, len(reachable_all) * default_slots),
            "utilization_pct": 0.0 if reachable_all else 100.0,
            "is_vram_warm": False,
            "best_node_name": reachable_all[0].get("node_name", "worker") if reachable_all else "offline",
            "healthy": len(reachable_all) > 0,
        }

    reachable_hosts = [h for h in matching_hosts if h.get("reachable")]
    total_free = 0
    total_max = 0
    is_warm = False
    best_node = None
    best_ratio = 999.0

    for h in reachable_hosts:
        host_ip = h.get("host", "")
        max_s = int(node_limits.get(host_ip, default_slots))
        act_s = sum(1 for r in (active_requests or []) if r.get("target_host") == host_ip)
        free_s = max(0, max_s - act_s)
        total_free += free_s
        total_max += max_s

        running = h.get("running_models") or []
        host_warm = any(
            (rm.get("name") in norm_backends) or (rm.get("model") in norm_backends)
            for rm in running
            if isinstance(rm, dict)
        )
        if host_warm:
            is_warm = True

        ratio = (act_s / float(max(1, max_s))) - (0.05 if host_warm else 0.0)
        if ratio < best_ratio:
            best_ratio = ratio
            best_node = h.get("node_name") or host_ip

    util_pct = round(((total_max - total_free) / float(max(1, total_max))) * 100.0, 1) if total_max > 0 else 100.0
    return {
        "reachable_nodes": len(reachable_hosts),
        "total_nodes": len(matching_hosts),
        "free_slots": total_free,
        "max_slots": total_max,
        "utilization_pct": util_pct,
        "is_vram_warm": is_warm,
        "best_node_name": best_node or (matching_hosts[0].get("node_name", "offline") if matching_hosts else "offline"),
        "healthy": len(reachable_hosts) > 0,
    }


def _get_session_affinity(session_id: str, ttl_sec: int) -> Optional[Dict[str, Any]]:
    sid = (session_id or "").strip()
    if not sid:
        return None
    now = time.time()
    with _AFFINITY_LOCK:
        rec = _SESSION_AFFINITY.get(sid)
        if not rec:
            return None
        if (now - float(rec.get("ts", 0.0))) > float(ttl_sec):
            _SESSION_AFFINITY.pop(sid, None)
            return None
        return dict(rec)


def _set_session_affinity(session_id: str, model: str, node: str) -> None:
    sid = (session_id or "").strip()
    if not sid or not model:
        return
    now = time.time()
    with _AFFINITY_LOCK:
        _SESSION_AFFINITY[sid] = {"model": model, "node": node, "ts": now}
        if len(_SESSION_AFFINITY) > 1000:
            oldest = sorted(_SESSION_AFFINITY.items(), key=lambda kv: float(kv[1].get("ts", 0.0)))[:200]
            for k, _ in oldest:
                _SESSION_AFFINITY.pop(k, None)


def score_candidates(
    category: str,
    strategy: str,
    mode: str,
    tier_id: str,
    allowed_models: Optional[List[str]],
    cfg: Dict[str, Any],
    litellm_models: Optional[List[Dict[str, Any]]],
    inv_hosts: List[Dict[str, Any]],
    active_requests: List[Dict[str, Any]],
    qos_config: Optional[Dict[str, Any]],
    sticky_model: str = "",
) -> List[Dict[str, Any]]:
    """Scores and ranks all discovered models with full eligibility & breakdown."""
    global _RR_COUNTER
    model_entries = _build_model_entries(litellm_models, cfg)
    cat_rule = (cfg.get("category_rules") or {}).get(category) or {}
    rule_enabled = bool(cat_rule.get("enabled", True))
    preferred_model = str(cat_rule.get("preferred_model") or "").strip() if rule_enabled else ""
    fallback_model = str(cat_rule.get("fallback_model") or "").strip() if rule_enabled else ""

    respect_tier = bool(cfg.get("respect_tier_limits", True))
    respect_allowed = bool(cfg.get("respect_allowed_models", True))
    user_rank = TIER_RANK.get(tier_id, 2)
    allowed_set = set(str(m).strip() for m in (allowed_models or []) if str(m).strip())

    with _RR_LOCK:
        _RR_COUNTER = (_RR_COUNTER + 1) % 100000
        rr_seed = _RR_COUNTER

    results: List[Dict[str, Any]] = []
    sorted_names = sorted(model_entries.keys())
    for idx, m_name in enumerate(sorted_names):
        prof = model_entries[m_name]
        tele = _compute_live_model_telemetry(
            m_name,
            prof.get("backend_models") or [],
            inv_hosts,
            active_requests,
            qos_config,
        )

        eligible = True
        rejection_reason = ""
        if not prof.get("enabled", True):
            eligible = False
            rejection_reason = "Modelo deshabilitado en Smart Router"
        elif respect_allowed and allowed_set and m_name not in allowed_set:
            eligible = False
            rejection_reason = "No autorizado en allowed_models del usuario"
        elif respect_tier and TIER_RANK.get(prof.get("min_tier", "tier-basic"), 1) > user_rank:
            eligible = False
            rejection_reason = f"Requiere {prof['min_tier']} (usuario: {tier_id})"
        elif not tele["healthy"]:
            eligible = False
            rejection_reason = "Sin nodos alcanzables"

        cap_score = float((prof.get("capabilities") or {}).get(category, 0.5))
        cap_boost = 0.0
        if mode != "load_balance_only":
            if m_name == preferred_model:
                cap_boost = 0.18
            elif m_name == fallback_model:
                cap_boost = 0.02

        max_s = max(1, tele["max_slots"])
        health_score = (tele["free_slots"] / float(max_s)) if tele["healthy"] else 0.0
        if tele["free_slots"] <= 0 and tele["healthy"]:
            health_score = 0.05

        warm_score = 1.0 if tele["is_vram_warm"] else 0.0
        cost_norm = 1.0 - ((int(prof.get("cost_tier", 1)) - 1) / 2.0)  # 1->1.0, 2->0.5, 3->0.0
        speed_norm = float(prof.get("speed_score", 0.7))
        efficiency_score = (cost_norm * 0.6) + (speed_norm * 0.4)
        sticky_boost = (
            float(cfg.get("kv_sticky_boost", 0.25))
            if (sticky_model and m_name == sticky_model and eligible and tele["free_slots"] > 0)
            else 0.0
        )

        if mode == "load_balance_only":
            # Pure health + free slot load balancing + warm tie-break + round-robin jitter
            rr_bonus = 0.02 if ((idx + rr_seed) % max(1, len(sorted_names)) == 0) else 0.0
            total = (health_score * 0.70) + (warm_score * 0.18) + (speed_norm * 0.10) + rr_bonus + sticky_boost
        elif strategy == "quality_first":
            total = ((cap_score + cap_boost) * 0.72) + (health_score * 0.18) + (warm_score * 0.06) + (efficiency_score * 0.04) + sticky_boost
        elif strategy == "cost_speed":
            total = (efficiency_score * 0.48) + ((cap_score + cap_boost) * 0.27) + (health_score * 0.15) + (warm_score * 0.10) + sticky_boost
        elif strategy == "vram_warm":
            total = (warm_score * 0.45) + (health_score * 0.25) + ((cap_score + cap_boost) * 0.22) + (efficiency_score * 0.08) + sticky_boost
        else:  # balanced
            total = ((cap_score + cap_boost) * 0.56) + (health_score * 0.22) + (warm_score * 0.11) + (efficiency_score * 0.11) + sticky_boost

        results.append({
            "model_name": m_name,
            "backend_models": prof.get("backend_models") or [],
            "min_tier": prof.get("min_tier", "tier-basic"),
            "cost_tier": prof.get("cost_tier", 1),
            "speed_score": prof.get("speed_score", 0.7),
            "eligible": eligible,
            "rejection_reason": rejection_reason,
            "score": round(total if eligible else -1.0, 4),
            "capability_score": round(cap_score, 2),
            "rule_boost": round(cap_boost, 2),
            "sticky_boost": round(sticky_boost, 2),
            "health_score": round(health_score, 2),
            "warm_score": round(warm_score, 2),
            "efficiency_score": round(efficiency_score, 2),
            "reachable_nodes": tele["reachable_nodes"],
            "free_slots": tele["free_slots"],
            "max_slots": tele["max_slots"],
            "utilization_pct": tele["utilization_pct"],
            "is_vram_warm": tele["is_vram_warm"],
            "best_node_name": tele["best_node_name"],
        })

    results.sort(key=lambda c: (1 if c["eligible"] else 0, c["score"]), reverse=True)
    return results


# ==============================================================================
# BANNER, HEADER SANITIZATION & STATS
# ==============================================================================
def _ascii_header_value(val: str, max_len: int = 180) -> str:
    """Ensures HTTP headers are strictly ASCII/latin-1 safe for BaseHTTPRequestHandler."""
    normalized = unicodedata.normalize("NFKD", str(val or ""))
    ascii_only = normalized.encode("ascii", "ignore").decode("ascii")
    cleaned = re.sub(r"[\r\n\t]+", " ", ascii_only).strip()
    return cleaned[:max_len]


def _format_sse_banner(res: Dict[str, Any], include_details: bool = True) -> str:
    model = res["selected_model"]
    if res["decision"] == "load_balanced":
        if not include_details:
            return f"> ⚖️ **[Sarrera Router]** Balanceado a `{model}`.\n\n"
        return (
            f"> ⚖️ **[Sarrera Router]** Balanceado a `{model}` "
            f"(Nodo `{res['best_node_name']}` · {'VRAM caliente' if res['is_vram_warm'] else 'Carga óptima'} · "
            f"{res['latency_ms']} ms)\n\n"
        )

    if not include_details:
        return f"> 🧭 **[Sarrera Router]** Modelo seleccionado: `{model}` ({res['category_label']}).\n\n"

    conf_pct = int(round(float(res.get("confidence", 0.0)) * 100))
    clf_label = "Híbrido Mini-LLM" if res.get("classifier") == "hybrid_llm" else "Heurístico"
    vram_txt = "VRAM caliente" if res.get("is_vram_warm") else f"Nodo `{res['best_node_name']}` libre"
    return (
        f"> 🧭 **[Sarrera Router]** Modelo seleccionado: `{model}` "
        f"({res['category_label']} · {conf_pct}% [{clf_label}] · {vram_txt} · "
        f"Estrategia `{res['strategy']}` · {res['latency_ms']} ms)\n\n"
    )


def _record_router_event(res: Dict[str, Any], user_label: str, tier_id: str):
    with _STATS_LOCK:
        ROUTER_COUNTERS["total_evaluated"] += 1
        decision = res["decision"]
        if decision == "routed":
            ROUTER_COUNTERS["routed"] += 1
        elif decision == "load_balanced":
            ROUTER_COUNTERS["load_balanced"] += 1
        else:
            ROUTER_COUNTERS["passthrough"] += 1

        clf = res.get("classifier", "none")
        if clf == "heuristic":
            ROUTER_COUNTERS["heuristic_hits"] += 1
        elif clf == "hybrid_llm":
            ROUTER_COUNTERS["llm_classifier_hits"] += 1

        if res.get("llm_fallback"):
            ROUTER_COUNTERS["llm_classifier_fallbacks"] += 1

        if res.get("kv_sticky_hit"):
            ROUTER_COUNTERS["kv_sticky_hits"] += 1

        ROUTER_COUNTERS["total_latency_ms"] += float(res.get("latency_ms", 0.0))

        cat = res.get("category") or "none"
        ROUTER_COUNTERS["by_category"][cat] = ROUTER_COUNTERS["by_category"].get(cat, 0) + 1
        sel = res.get("selected_model") or ""
        ROUTER_COUNTERS["by_selected_model"][sel] = ROUTER_COUNTERS["by_selected_model"].get(sel, 0) + 1
        mode = res.get("mode") or "auto_only"
        ROUTER_COUNTERS["by_mode"][mode] = ROUTER_COUNTERS["by_mode"].get(mode, 0) + 1
        ROUTER_COUNTERS["by_tier"][tier_id] = ROUTER_COUNTERS["by_tier"].get(tier_id, 0) + 1

        ROUTER_HISTORY.insert(0, {
            "id": f"rt-{secrets.token_hex(4)}",
            "timestamp": int(time.time()),
            "user": user_label,
            "tier": tier_id,
            "mode": mode,
            "strategy": res.get("strategy", "balanced"),
            "decision": decision,
            "original_model": res.get("original_model", ""),
            "selected_model": sel,
            "category": cat,
            "category_label": res.get("category_label", cat),
            "classifier": clf,
            "confidence": res.get("confidence", 0.0),
            "best_node_name": res.get("best_node_name", ""),
            "is_vram_warm": bool(res.get("is_vram_warm", False)),
            "kv_sticky_hit": bool(res.get("kv_sticky_hit", False)),
            "latency_ms": res.get("latency_ms", 0.0),
            "reason": res.get("reason", ""),
        })
        del ROUTER_HISTORY[100:]


# ==============================================================================
# MAIN ORCHESTRATION ENTRYPOINT
# ==============================================================================
def route_inference_request(
    body: Dict[str, Any],
    requested_model: str = "",
    tier_id: str = "tier-standard",
    user_id: str = "client",
    user_email: str = "",
    groups: Optional[List[str]] = None,
    allowed_models: Optional[List[str]] = None,
    litellm_models: Optional[List[Dict[str, Any]]] = None,
    inv_hosts: Optional[List[Dict[str, Any]]] = None,
    active_requests: Optional[List[Dict[str, Any]]] = None,
    qos_config: Optional[Dict[str, Any]] = None,
    litellm_host: str = "http://litellm:4000",
    litellm_key: str = "",
    record_stats: bool = True,
    override_mode: Optional[str] = None,
    override_strategy: Optional[str] = None,
    force_llm_classifier: Optional[bool] = None,
    session_id: Optional[str] = None,
) -> Dict[str, Any]:
    """
    Evaluates an incoming inference request and decides the optimal target model.
    """
    t_start = time.perf_counter()
    cfg = load_router_config()
    enabled = bool(cfg.get("enabled", True))
    mode = override_mode if override_mode in ROUTING_MODES else str(cfg.get("routing_mode", "auto_only"))
    strategy = override_strategy if override_strategy in STRATEGIES else str(cfg.get("strategy", "balanced"))
    virtual_id = str(cfg.get("virtual_model_id") or "sarrera-auto").strip()
    fallback_default = str(cfg.get("default_fallback_model") or "basic-coder").strip()
    bypass_set = set(cfg.get("bypass_models") or [])

    req_model = str(requested_model or body.get("model") or "").strip()
    is_auto_request = req_model.lower() in ("", "auto", virtual_id.lower(), "sarrera-auto")

    user_label = user_email or user_id or "client"
    inv_hosts = inv_hosts or []
    active_requests = active_requests or []

    def _finalize(res: Dict[str, Any]) -> Dict[str, Any]:
        res["latency_ms"] = round((time.perf_counter() - t_start) * 1000.0, 2)
        if res["decision"] in ("routed", "load_balanced") and cfg.get("notify_client_on_route", True):
            res["notify_banner"] = _format_sse_banner(res, include_details=bool(cfg.get("include_details_in_banner", True)))
        else:
            res["notify_banner"] = ""

        res["headers"] = {
            "X-Sarrera-Router-Decision": _ascii_header_value(res["decision"]),
            "X-Sarrera-Router-Mode": _ascii_header_value(res["mode"]),
            "X-Sarrera-Router-Strategy": _ascii_header_value(res["strategy"]),
            "X-Sarrera-Router-Original-Model": _ascii_header_value(res["original_model"] or virtual_id),
            "X-Sarrera-Router-Model": _ascii_header_value(res["selected_model"]),
            "X-Sarrera-Router-Category": _ascii_header_value(res["category"]),
            "X-Sarrera-Router-Classifier": _ascii_header_value(res["classifier"]),
            "X-Sarrera-Router-Confidence": _ascii_header_value(str(res["confidence"])),
            "X-Sarrera-Router-Node": _ascii_header_value(res["best_node_name"]),
            "X-Sarrera-Router-KV-Sticky": "hit" if res.get("kv_sticky_hit") else "miss",
            "X-Sarrera-Router-Reason": _ascii_header_value(res["reason"]),
        }
        if cfg.get("inject_langfuse_metadata", True):
            res["langfuse_metadata"] = {
                "decision": res["decision"],
                "mode": res["mode"],
                "strategy": res["strategy"],
                "original_model": res["original_model"],
                "selected_model": res["selected_model"],
                "category": res["category"],
                "classifier": res["classifier"],
                "confidence": res["confidence"],
                "best_node_name": res["best_node_name"],
                "is_vram_warm": res["is_vram_warm"],
                "kv_sticky_hit": bool(res.get("kv_sticky_hit", False)),
                "latency_ms": res["latency_ms"],
            }
        else:
            res["langfuse_metadata"] = None

        if record_stats:
            _record_router_event(res, user_label, tier_id)
        return res

    # 1. Disabled router -> pass through (resolve virtual model to fallback)
    if not enabled:
        target = fallback_default if is_auto_request else req_model
        return _finalize({
            "decision": "passthrough",
            "routed": False,
            "mode": "disabled",
            "strategy": strategy,
            "original_model": req_model,
            "selected_model": target,
            "category": "none",
            "category_label": "Router desactivado",
            "classifier": "none",
            "confidence": 1.0,
            "llm_fallback": False,
            "reason": "Smart Router disabled; fallback applied for virtual model" if is_auto_request else "Smart Router disabled",
            "best_node_name": "-",
            "is_vram_warm": False,
            "candidates": [],
        })

    # 2. Bypass models check (only applies when not requesting sarrera-auto)
    if not is_auto_request and req_model in bypass_set:
        return _finalize({
            "decision": "passthrough",
            "routed": False,
            "mode": mode,
            "strategy": strategy,
            "original_model": req_model,
            "selected_model": req_model,
            "category": "none",
            "category_label": "Bypass configurado",
            "classifier": "none",
            "confidence": 1.0,
            "llm_fallback": False,
            "reason": f"Model '{req_model}' is in bypass_models",
            "best_node_name": "-",
            "is_vram_warm": False,
            "candidates": [],
        })

    # 3. Mode A (auto_only): explicit model requests pass through unchanged
    if mode == "auto_only" and not is_auto_request:
        return _finalize({
            "decision": "passthrough",
            "routed": False,
            "mode": mode,
            "strategy": strategy,
            "original_model": req_model,
            "selected_model": req_model,
            "category": "none",
            "category_label": "Modelo explícito",
            "classifier": "none",
            "confidence": 1.0,
            "llm_fallback": False,
            "reason": f"auto_only mode: explicit model '{req_model}' preserved",
            "best_node_name": "-",
            "is_vram_warm": False,
            "candidates": [],
        })

    # 4. Mode C (load_balance_only) with lb_scope == auto_only and explicit model
    if mode == "load_balance_only" and cfg.get("lb_scope", "all") == "auto_only" and not is_auto_request:
        return _finalize({
            "decision": "passthrough",
            "routed": False,
            "mode": mode,
            "strategy": strategy,
            "original_model": req_model,
            "selected_model": req_model,
            "category": "none",
            "category_label": "Modelo explícito",
            "classifier": "none",
            "confidence": 1.0,
            "llm_fallback": False,
            "reason": f"load_balance_only (scope=auto_only): explicit model '{req_model}' preserved",
            "best_node_name": "-",
            "is_vram_warm": False,
            "candidates": [],
        })

    # 5. Classification step (skipped in load_balance_only)
    llm_fallback = False
    if mode == "load_balance_only":
        category = "general_chat"
        category_label = "Solo Balanceo de Carga"
        confidence = 1.0
        classifier_used = "load_balance_only"
        cls_signals = ["classification_skipped"]
    else:
        heur = classify_heuristic(body, long_context_threshold=int(cfg.get("long_context_token_threshold", 3000)))
        category = heur["category"]
        category_label = heur["category_label"]
        confidence = heur["confidence"]
        classifier_used = "heuristic"
        cls_signals = list(heur.get("signals") or [])

        llm_cfg = cfg.get("llm_classifier") or {}
        llm_enabled = bool(llm_cfg.get("enabled", False)) if force_llm_classifier is None else bool(force_llm_classifier)
        conf_threshold = float(llm_cfg.get("confidence_threshold", 0.72))

        if llm_enabled and confidence < conf_threshold:
            full_text, _, _, _ = _extract_prompt_and_features(body)
            if full_text:
                llm_res, llm_err = classify_with_mini_llm(
                    full_text,
                    llm_cfg=llm_cfg,
                    litellm_host=litellm_host,
                    litellm_key=litellm_key,
                )
                if llm_res is not None:
                    category = llm_res["category"]
                    category_label = llm_res["category_label"]
                    confidence = llm_res["confidence"]
                    classifier_used = "hybrid_llm"
                    cls_signals.append(f"llm_override:{llm_res.get('reason', '')}")
                else:
                    llm_fallback = True
                    cls_signals.append(f"llm_fallback:{llm_err}")

    # 6. Score candidates and select best eligible model (with optional KV-cache sticky session affinity)
    kv_sticky_enabled = bool(cfg.get("kv_sticky_routing", True))
    kv_ttl = int(cfg.get("kv_sticky_ttl_sec", 300))
    sid = (session_id or "").strip()
    aff = _get_session_affinity(sid, kv_ttl) if (kv_sticky_enabled and sid) else None
    sticky_model = str(aff.get("model") or "") if aff else ""

    candidates = score_candidates(
        category=category,
        strategy=strategy,
        mode=mode,
        tier_id=tier_id,
        allowed_models=allowed_models,
        cfg=cfg,
        litellm_models=litellm_models,
        inv_hosts=inv_hosts,
        active_requests=active_requests,
        qos_config=qos_config,
        sticky_model=sticky_model,
    )

    eligible_list = [c for c in candidates if c["eligible"]]
    kv_sticky_hit = False
    if eligible_list:
        winner = eligible_list[0]
        selected_model = winner["model_name"]
        best_node_name = winner["best_node_name"]
        is_vram_warm = winner["is_vram_warm"]
        kv_sticky_hit = bool(sticky_model and selected_model == sticky_model)
        reason = (
            f"Load-balanced to {selected_model} on {best_node_name} (score={winner['score']})"
            if mode == "load_balance_only"
            else f"Category={category} ({classifier_used}, conf={confidence}) -> {selected_model} via {strategy} (score={winner['score']})"
        )
        if kv_sticky_hit:
            reason += " [KV-Sticky]"
    else:
        # No fully eligible model; pick best allowed fallback if possible
        allowed_set = set(str(m).strip() for m in (allowed_models or []) if str(m).strip())
        if allowed_set and fallback_default not in allowed_set:
            selected_model = sorted(allowed_set)[0]
        else:
            selected_model = fallback_default if is_auto_request else req_model
        best_node_name = "fallback"
        is_vram_warm = False
        reason = f"No healthy/eligible candidate matched; fallback to {selected_model}"

    if kv_sticky_enabled and sid and selected_model:
        _set_session_affinity(sid, selected_model, best_node_name)

    decision = "load_balanced" if mode == "load_balance_only" else "routed"
    return _finalize({
        "decision": decision,
        "routed": selected_model != req_model or is_auto_request,
        "mode": mode,
        "strategy": strategy,
        "original_model": req_model or virtual_id,
        "selected_model": selected_model,
        "category": category,
        "category_label": category_label,
        "classifier": classifier_used,
        "confidence": confidence,
        "signals": cls_signals,
        "llm_fallback": llm_fallback,
        "kv_sticky_hit": kv_sticky_hit,
        "reason": reason,
        "best_node_name": best_node_name,
        "is_vram_warm": is_vram_warm,
        "candidates": candidates,
    })


# ==============================================================================
# PORTAL STATUS SNAPSHOT
# ==============================================================================
def get_router_status_snapshot(
    litellm_models: Optional[List[Dict[str, Any]]] = None,
    inv_hosts: Optional[List[Dict[str, Any]]] = None,
    active_requests: Optional[List[Dict[str, Any]]] = None,
    qos_config: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    cfg = load_router_config()
    model_entries = _build_model_entries(litellm_models, cfg)
    inv_hosts = inv_hosts or []
    active_requests = active_requests or []

    models_catalog: List[Dict[str, Any]] = []
    for m_name in sorted(model_entries.keys()):
        prof = copy.deepcopy(model_entries[m_name])
        tele = _compute_live_model_telemetry(
            m_name,
            prof.get("backend_models") or [],
            inv_hosts,
            active_requests,
            qos_config,
        )
        prof["telemetry"] = tele
        models_catalog.append(prof)

    with _STATS_LOCK:
        counters_copy = copy.deepcopy(ROUTER_COUNTERS)
        history_copy = copy.deepcopy(ROUTER_HISTORY[:50])

    total_eval = max(1, counters_copy.get("total_evaluated", 0))
    counters_copy["avg_latency_ms"] = round(
        counters_copy.get("total_latency_ms", 0.0) / float(total_eval), 2
    )

    return {
        "config": cfg,
        "counters": counters_copy,
        "history": history_copy,
        "categories": TASK_CATEGORIES,
        "presets": list(ROUTER_PRESETS.values()),
        "models_catalog": models_catalog,
    }
