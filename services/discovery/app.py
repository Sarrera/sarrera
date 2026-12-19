import os
import json
import time
import secrets
import logging
import socket
import threading
from concurrent.futures import ThreadPoolExecutor
from http.server import HTTPServer, ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs
import urllib.request
import urllib.error

import guardrails_engine as guardrails
import router_engine as smart_router
import pools_analytics_engine as pools_analytics
import policy_engine as governance_policies

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")

LITELLM_HOST = os.environ.get("LITELLM_HOST", "http://litellm:4000")
LITELLM_KEY = os.environ.get("LITELLM_MASTER_KEY", "sk-master-platform-key-change-me")
AUTH_HOST = os.environ.get("AUTH_HOST", "http://auth:8002")
AGENTS_HOST = os.environ.get("AGENTS_HOST", "http://agents:8003").rstrip("/")
PORT = int(os.environ.get("PORT", "8001"))
_DEFAULT_DISCOVERY_DATA_DIR = "/data" if os.path.isdir("/data") and os.access("/data", os.W_OK) else "/tmp"
CUSTOM_HOSTS_FILE = os.environ.get(
    "CUSTOM_HOSTS_FILE",
    os.path.join(_DEFAULT_DISCOVERY_DATA_DIR, "sarrera_custom_hosts.json"),
)
QOS_CONFIG_FILE = os.environ.get("QOS_CONFIG_FILE", "/tmp/sarrera_qos_config.json")

# Active or recent model pull tasks: key = f"{host}|{model}"
ACTIVE_PULLS = {}
PULLS_LOCK = threading.Lock()

# Cache for hosts inventory to make real-time /qos/status polling sub-millisecond
_INVENTORY_CACHE = {"timestamp": 0.0, "data": None}
_INVENTORY_LOCK = threading.Lock()
_INVENTORY_PROBE_LOCK = threading.Lock()
INVENTORY_CACHE_TTL = 3.0

# Short cache for DNS resolvability checks so optional containers (ai-ollama-local) never stall 5s
_DNS_CACHE = {}
_DNS_CACHE_LOCK = threading.Lock()

# Cache for LiteLLM /model/info so inference routing stays sub-millisecond
_LITELLM_MODELS_CACHE = {"timestamp": 0.0, "data": None}
_LITELLM_MODELS_LOCK = threading.Lock()
LITELLM_MODELS_CACHE_TTL = 5.0

# Cache for LiteLLM API key -> tier resolution
_KEY_TIER_CACHE = {}
_KEY_CACHE_LOCK = threading.Lock()

# ==============================================================================
# SARRERA QoS, CAPACITY & PRIORITY QUEUE ENGINE
# ==============================================================================
QOS_COND = threading.Condition()
ACTIVE_REQUESTS = {}   # req_id -> dict
WAITING_QUEUE = []     # list of dicts, sorted dynamically by priority/FIFO
QOS_HISTORY = []       # ring buffer (last 40 completed/rejected/overflowed requests)
QOS_COUNTERS = {
    "total_requests": 0,
    "completed": 0,
    "queued_count": 0,
    "notified_count": 0,
    "overflow_count": 0,
    "rejected_429_count": 0,
    "timeout_count": 0,
    "reclaim_events": 0,
    "total_wait_ms": 0,
    "by_tier": {
        "tier-premium": {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0},
        "tier-standard": {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0},
        "tier-basic": {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0},
    },
}

# v1.16.0: Real Efficiency, Idle VRAM & P95 Queue Wait-Time telemetry
MODEL_LAST_USED = {}       # (host_ip, normalized_model) -> epoch float
QOS_WAIT_SAMPLES = {}      # tier_id -> list of wait_ms (capped at 200 per tier)
_NOTIFY_LAST_SENT = {}     # event_type -> epoch float (debounce alert storms)
_NOTIFY_LOCK = threading.Lock()

DEFAULT_QOS_CONFIG = {
    "active_mode": "queue_notify",  # queue_notify | overflow_fallback | queue_silent | fast_reject_429
    "enable_tier_priority": True,
    "enable_over_quota_borrowing": True,
    "notify_client_on_queue": True,
    "enable_overflow_fallback": True,
    "queue_timeout_sec": 60,
    "max_global_queue_size": 40,
    "default_node_max_slots": 2,
    "node_limits": {
        "192.168.252.46": 2,
        "192.168.252.47": 2,
        "192.168.252.50": 2,
    },
    "tier_policies": {
        "tier-premium": {
            "tier_id": "tier-premium",
            "label": "Tier Premium (VIP / Prioridad Alta)",
            "priority": 100,
            "max_concurrent": 6,
            "max_queue_size": 25,
            "queue_timeout_sec": 90,
            "saturation_policy": "queue_notify",
            "fallback_model": "basic-coder",
            "notify_client": True,
        },
        "tier-standard": {
            "tier_id": "tier-standard",
            "label": "Tier Standard (Prioridad Media)",
            "priority": 50,
            "max_concurrent": 4,
            "max_queue_size": 20,
            "queue_timeout_sec": 60,
            "saturation_policy": "queue_notify",
            "fallback_model": "basic-coder",
            "notify_client": True,
        },
        "tier-basic": {
            "tier_id": "tier-basic",
            "label": "Tier Basic (Entrada / Best-Effort)",
            "priority": 10,
            "max_concurrent": 2,
            "max_queue_size": 15,
            "queue_timeout_sec": 45,
            "saturation_policy": "queue_notify",
            "fallback_model": "",
            "notify_client": True,
        },
    },
}

IGNORE_HOSTS = {
    "gpu-premium-node",
    "gpu-entry-node",
    "cpu-cluster-node",
    "ai-ollama-local",
    "ollama-local",
    "localhost",
    "127.0.0.1",
    "os.environ",
    ""
}


def load_custom_hosts():
    if not os.path.exists(CUSTOM_HOSTS_FILE):
        return []
    try:
        with open(CUSTOM_HOSTS_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
            return data if isinstance(data, list) else []
    except Exception as e:
        logging.warning(f"Failed to load custom hosts: {e}")
        return []


def save_custom_hosts(hosts):
    try:
        with open(CUSTOM_HOSTS_FILE, "w", encoding="utf-8") as f:
            json.dump(hosts, f, indent=2)
    except Exception as e:
        logging.warning(f"Failed to save custom hosts: {e}")


def resolve_api_base(api_base: str) -> str:
    """Resolves LiteLLM 'os.environ/VAR_NAME' references using container environment."""
    if not api_base:
        return ""
    cleaned = api_base.strip()
    if cleaned.startswith("os.environ/"):
        env_key = cleaned.split("/", 1)[1].strip()
        return os.environ.get(env_key, cleaned)
    return cleaned


def detect_node_engine(api_base: str, explicit_engine: str = "") -> str:
    """Detect inference backend engine ('ollama' or 'magnitude') from override or URL."""
    exp = (explicit_engine or "").strip().lower()
    if exp in ("ollama", "magnitude"):
        return exp
    resolved = resolve_api_base(api_base).strip()
    if not resolved:
        return "ollama"
    if not resolved.startswith("http://") and not resolved.startswith("https://"):
        resolved_parse = f"http://{resolved}"
    else:
        resolved_parse = resolved
    parsed = urlparse(resolved_parse)
    host = (parsed.hostname or "").lower()
    path = (parsed.path or "").lower()
    if parsed.port == 10100 or "/inference/v1" in path or "/inference/anthropic" in path or "magnitude" in host:
        return "magnitude"
    return "ollama"


def _magnitude_root_url(api_base: str) -> str:
    resolved = normalize_api_base(api_base, engine="magnitude")
    parsed = urlparse(resolved)
    scheme = parsed.scheme or "http"
    host = parsed.hostname or ""
    port = parsed.port or 10100
    return f"{scheme}://{host}:{port}"


def normalize_api_base(api_base: str, engine: str = "") -> str:
    resolved = resolve_api_base(api_base).rstrip("/")
    if not resolved:
        return ""
    if not resolved.startswith("http://") and not resolved.startswith("https://"):
        resolved = f"http://{resolved}"
    eng = detect_node_engine(resolved, engine)
    parsed = urlparse(resolved)
    host = parsed.hostname or ""
    port = parsed.port
    scheme = parsed.scheme or "http"
    if eng == "magnitude":
        eff_port = 10100 if (not port or port in (9100, 8080)) else port
        path = (parsed.path or "").rstrip("/")
        if not path:
            path = "/inference/v1"
        elif path.endswith("/inference/anthropic"):
            path = path[: -len("/inference/anthropic")] + "/inference/v1"
        return f"{scheme}://{host}:{eff_port}{path}"
    if not port or port == 9100 or port == 8080:
        return f"{scheme}://{host}:11434"
    return resolved


def extract_host(api_base: str) -> str:
    resolved = resolve_api_base(api_base)
    if not resolved or resolved.startswith("os.environ/"):
        return ""
    parsed = urlparse(resolved)
    host = parsed.hostname or ""
    if not host and resolved:
        host = resolved.replace("http://", "").replace("https://", "").split(":")[0].split("/")[0]
    return host


def is_port_open(host, port, timeout=0.4):
    import socket
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except Exception:
        return False


def resolve_ollama_action_url(api_base: str) -> str:
    """Returns the reachable Ollama URL, falling back to http://ai-ollama-local:11434 when targeting MANAGER_HOST."""
    resolved = normalize_api_base(api_base)
    manager_host = extract_host(os.environ.get("MANAGER_HOST", ""))
    target_host = extract_host(resolved)
    if manager_host and (target_host == manager_host or target_host == "ai-ollama-local"):
        if not is_port_open(manager_host, 11434, timeout=0.3):
            return "http://ai-ollama-local:11434"
    return resolved


def _can_resolve_host(hostname: str, ttl: float = 60.0) -> bool:
    """Cached DNS resolvability check so missing optional Docker aliases fail in <1ms."""
    host = (hostname or "").strip().lower()
    if not host:
        return False
    now = time.monotonic()
    with _DNS_CACHE_LOCK:
        cached = _DNS_CACHE.get(host)
        if cached is not None and (now - cached[0]) < ttl:
            return cached[1]
    ok = False
    try:
        socket.getaddrinfo(host, None)
        ok = True
    except OSError:
        ok = False
    with _DNS_CACHE_LOCK:
        _DNS_CACHE[host] = (now, ok)
    return ok


def _url_port_open(url: str, default_port: int, timeout: float = 0.45) -> bool:
    try:
        parsed = urlparse(url)
        host = parsed.hostname or ""
        port = parsed.port or default_port
        if not host:
            return False
        if not _can_resolve_host(host):
            return False
        return is_port_open(host, port, timeout=timeout)
    except Exception:
        return False


def probe_ollama_node(api_base: str, timeout=3.0):
    """Probes an Ollama endpoint for version, latency, installed models (/api/tags), and loaded VRAM models (/api/ps)."""
    resolved = normalize_api_base(api_base)
    manager_host = extract_host(os.environ.get("MANAGER_HOST", ""))
    target_host = extract_host(resolved)
    candidates = [resolved]
    if manager_host and target_host == manager_host and _can_resolve_host("ai-ollama-local"):
        candidates.append("http://ai-ollama-local:11434")

    version_data = {}
    latency_ms = 0
    active_url = resolved
    last_err = "Inference port 11434 unreachable"
    reachable = False

    for cand in candidates:
        if not _url_port_open(cand, 11434, timeout=0.45):
            last_err = f"Port unreachable on {cand}"
            continue
        start = time.monotonic()
        try:
            req = urllib.request.Request(f"{cand}/api/version")
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                latency_ms = int((time.monotonic() - start) * 1000)
                version_data = json.loads(resp.read().decode("utf-8") or "{}")
                active_url = cand
                reachable = True
                break
        except Exception as e:
            last_err = e

    if not reachable:
        return {
            "engine": "ollama",
            "reachable": False,
            "api_base": resolved,
            "models": [],
            "models_detail": [],
            "running_models": [],
            "capabilities": {},
            "error": str(last_err),
        }

    models = []
    models_detail = []
    try:
        req_tags = urllib.request.Request(f"{active_url}/api/tags")
        with urllib.request.urlopen(req_tags, timeout=timeout) as resp_tags:
            tags_data = json.loads(resp_tags.read().decode("utf-8") or "{}")
            for m in tags_data.get("models", []):
                m_name = m.get("name")
                if not m_name:
                    continue
                models.append(m_name)
                details = m.get("details") or {}
                models_detail.append({
                    "name": m_name,
                    "size_bytes": m.get("size", 0),
                    "modified_at": m.get("modified_at", ""),
                    "family": details.get("family", ""),
                    "parameter_size": details.get("parameter_size", ""),
                    "quantization_level": details.get("quantization_level", ""),
                })
    except Exception:
        pass

    running_models = []
    try:
        req_ps = urllib.request.Request(f"{active_url}/api/ps")
        with urllib.request.urlopen(req_ps, timeout=timeout) as resp_ps:
            ps_data = json.loads(resp_ps.read().decode("utf-8") or "{}")
            for rm in ps_data.get("models", []):
                rm_name = rm.get("name") or rm.get("model")
                if rm_name:
                    running_models.append({
                        "name": rm_name,
                        "size_bytes": rm.get("size", 0),
                        "size_vram": rm.get("size_vram", 0),
                        "expires_at": rm.get("expires_at", ""),
                    })
    except Exception:
        pass

    return {
        "engine": "ollama",
        "reachable": True,
        "latency_ms": latency_ms,
        "version": version_data.get("version", "unknown"),
        "models": models,
        "models_detail": models_detail,
        "running_models": running_models,
        "capabilities": {},
        "api_base": resolved,
    }


def probe_magnitude_node(api_base: str, timeout=3.0):
    """Probes a Magnitude node via OpenAI-compatible GET /inference/v1/models."""
    resolved = normalize_api_base(api_base, engine="magnitude")
    manager_host = extract_host(os.environ.get("MANAGER_HOST", ""))
    target_host = extract_host(resolved)
    candidates = [resolved]
    if manager_host and target_host == manager_host and _can_resolve_host("ai-magnitude-local"):
        candidates.append("http://ai-magnitude-local:10100/inference/v1")

    payload = {}
    latency_ms = 0
    version_str = "magnitude"
    last_err = "Inference port 10100 unreachable"
    reachable = False

    for cand in candidates:
        if not _url_port_open(cand, 10100, timeout=0.45):
            last_err = f"Port unreachable on {cand}"
            continue
        start = time.monotonic()
        try:
            req = urllib.request.Request(f"{cand.rstrip('/')}/models")
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                latency_ms = int((time.monotonic() - start) * 1000)
                payload = json.loads(resp.read().decode("utf-8") or "{}")
                ver_hdr = resp.headers.get("X-Magnitude-Version") or ""
                if isinstance(payload, dict) and payload.get("version"):
                    version_str = str(payload["version"])
                elif ver_hdr:
                    version_str = ver_hdr.strip()
                reachable = True
                break
        except Exception as e:
            last_err = e

    root_url = _magnitude_root_url(resolved)
    caps = {
        "tiered_memory": "GPU+RAM+NVMe",
        "shared_prefix_cache": True,
        "anthropic_api": f"{root_url}/inference/anthropic",
        "web_ui": root_url,
    }

    if not reachable:
        return {
            "engine": "magnitude",
            "reachable": False,
            "api_base": resolved,
            "models": [],
            "models_detail": [],
            "running_models": [],
            "capabilities": caps,
            "error": str(last_err),
        }

    models = []
    models_detail = []
    running_models = []
    raw_items = payload.get("data", []) if isinstance(payload, dict) else []
    for m in raw_items:
        if not isinstance(m, dict):
            continue
        m_id = str(m.get("id") or "").strip()
        if not m_id:
            continue
        models.append(m_id)
        size_b = int(m.get("size_bytes") or m.get("size") or 0)
        models_detail.append({
            "name": m_id,
            "size_bytes": size_b,
            "modified_at": str(m.get("created") or ""),
            "family": str(m.get("owned_by") or "magnitude"),
            "parameter_size": str(m.get("parameter_size") or ""),
            "quantization_level": str(m.get("quantization_level") or "GGUF"),
        })
        running_models.append({
            "name": m_id,
            "size_bytes": size_b,
            "size_vram": int(m.get("vram_bytes") or 0),
            "expires_at": "",
        })

    return {
        "engine": "magnitude",
        "reachable": True,
        "latency_ms": latency_ms,
        "version": version_str,
        "models": models,
        "models_detail": models_detail,
        "running_models": running_models,
        "capabilities": caps,
        "api_base": resolved,
    }


def probe_inference_node(api_base: str, engine: str = "", timeout=3.0):
    """Unified prober supporting both Ollama (:11434) and Magnitude (:10100)."""
    eng = detect_node_engine(api_base, engine)
    if eng == "magnitude":
        return probe_magnitude_node(api_base, timeout=timeout)
    return probe_ollama_node(api_base, timeout=timeout)


def fetch_litellm_models():
    url = f"{LITELLM_HOST.rstrip('/')}/model/info"
    req = urllib.request.Request(url)
    req.add_header("Authorization", f"Bearer {LITELLM_KEY}")
    try:
        with urllib.request.urlopen(req, timeout=4) as resp:
            if resp.status == 200:
                body = resp.read().decode("utf-8")
                data = json.loads(body).get("data", [])
                with _LITELLM_MODELS_LOCK:
                    _LITELLM_MODELS_CACHE["timestamp"] = time.monotonic()
                    _LITELLM_MODELS_CACHE["data"] = data
                return data
    except Exception as e:
        logging.error(f"Failed to fetch model info from {url}: {e}")
    return []


def get_cached_litellm_models(max_age=LITELLM_MODELS_CACHE_TTL):
    now = time.monotonic()
    with _LITELLM_MODELS_LOCK:
        cached = _LITELLM_MODELS_CACHE["data"]
        ts = _LITELLM_MODELS_CACHE["timestamp"]
    if cached is not None and (now - ts) < max_age:
        return cached
    if cached is not None:
        threading.Thread(target=fetch_litellm_models, daemon=True).start()
        return cached
    return fetch_litellm_models()


def get_registered_nodes():
    """
    Fetches all models registered in LiteLLM and combines them with configured
    cluster node environment variables and custom hosts to extract unique compute node hosts.
    """
    litellm_items = fetch_litellm_models()
    nodes = []
    seen_hosts = set()

    # 1. Static / Environment cluster nodes first so canonical names (sarrera-node-1, etc.) win
    env_nodes = [
        ("sarrera-node-1", os.environ.get("MANAGER_HOST", ""), "control-plane", "ollama"),
        ("sarrera-node-2", os.environ.get("GPU_ENTRY_HOST", ""), "gpu-worker", "ollama"),
        ("sarrera-node-3", os.environ.get("CPU_CLUSTER_HOST", ""), "cpu-worker", "ollama"),
        ("gpu-premium", os.environ.get("GPU_PREMIUM_HOST", ""), "gpu-premium", "ollama"),
        ("magnitude-node", os.environ.get("MAGNITUDE_HOST", ""), "magnitude-worker", "magnitude"),
    ]
    for default_name, env_base, role, default_eng in env_nodes:
        if not env_base:
            continue
        host = extract_host(env_base)
        if not host or host in IGNORE_HOSTS or host in seen_hosts:
            continue
        seen_hosts.add(host)
        eng = detect_node_engine(env_base, default_eng)
        nodes.append({
            "host": host,
            "node_name": default_name,
            "api_base": normalize_api_base(env_base, engine=eng),
            "role": role,
            "source": "cluster-env",
            "engine": eng,
        })

    # 2. Custom registered hosts
    for ch in load_custom_hosts():
        raw_base = ch.get("api_base", "")
        host = extract_host(raw_base) or ch.get("host", "")
        if not host or host in IGNORE_HOSTS or host in seen_hosts:
            continue
        seen_hosts.add(host)
        eng = detect_node_engine(raw_base or host, ch.get("engine", ""))
        nodes.append({
            "host": host,
            "node_name": ch.get("node_name") or host,
            "api_base": normalize_api_base(raw_base or host, engine=eng),
            "role": ch.get("role", "worker-node"),
            "source": "custom",
            "engine": eng,
        })

    # 3. Any additional hosts referenced in LiteLLM routes
    for item in litellm_items:
        params = item.get("litellm_params", {})
        raw_api_base = params.get("api_base", "")
        resolved_base = resolve_api_base(raw_api_base)
        model_name = item.get("model_name", "node")

        host = extract_host(resolved_base)
        if not host or host in IGNORE_HOSTS or host in seen_hosts:
            continue

        seen_hosts.add(host)
        eng = detect_node_engine(resolved_base)
        nodes.append({
            "host": host,
            "node_name": model_name,
            "api_base": normalize_api_base(resolved_base, engine=eng),
            "role": "litellm-route",
            "source": "litellm",
            "engine": eng,
        })

    return nodes


def get_hosts_inventory():
    """Returns full inventory of all compute hosts, their installed Ollama/Magnitude models, and LiteLLM routes."""
    litellm_items = fetch_litellm_models()
    nodes = get_registered_nodes()
    manager_host = extract_host(os.environ.get("MANAGER_HOST", ""))

    routes_by_host = {}
    for item in litellm_items:
        params = item.get("litellm_params", {})
        info = item.get("model_info", {})
        raw_api_base = params.get("api_base", "")
        resolved_base = resolve_api_base(raw_api_base)
        host = extract_host(resolved_base)
        if not host:
            continue
        if host in ("ai-ollama-local", "ai-magnitude-local") and manager_host:
            host = manager_host
        raw_model = params.get("model", "")
        backend_model = raw_model.split("/", 1)[1] if "/" in raw_model else raw_model
        route_entry = {
            "id": info.get("id", ""),
            "model_name": item.get("model_name", ""),
            "backend_model": backend_model,
            "raw_model": raw_model,
            "api_base": resolved_base,
            "rpm": params.get("rpm"),
            "tpm": params.get("tpm"),
            "weight": params.get("weight", 1),
        }
        routes_by_host.setdefault(host, []).append(route_entry)

    with PULLS_LOCK:
        pulls_snapshot = dict(ACTIVE_PULLS)

    def _probe_one(n):
        host = n["host"]
        api_base = n["api_base"]
        eng = n.get("engine", "ollama")
        probe = probe_inference_node(api_base, engine=eng, timeout=2.0)
        host_pulls = [
            v for k, v in pulls_snapshot.items() if k.startswith(f"{host}|")
        ]
        return {
            "host": host,
            "node_name": n["node_name"],
            "api_base": probe.get("api_base") or api_base,
            "role": n.get("role", "worker-node"),
            "source": n.get("source", "cluster"),
            "engine": probe.get("engine") or eng,
            "capabilities": probe.get("capabilities") or {},
            "reachable": probe.get("reachable", False),
            "latency_ms": probe.get("latency_ms"),
            "version": probe.get("version", "unknown"),
            "error": probe.get("error"),
            "models": probe.get("models", []),
            "models_detail": probe.get("models_detail", []),
            "running_models": probe.get("running_models", []),
            "litellm_routes": routes_by_host.get(host, []),
            "active_pulls": host_pulls,
        }

    if nodes:
        with ThreadPoolExecutor(max_workers=min(8, max(1, len(nodes)))) as ex:
            enriched_hosts = list(ex.map(_probe_one, nodes))
    else:
        enriched_hosts = []

    result = {
        "count": len(enriched_hosts),
        "hosts": enriched_hosts,
    }
    with _INVENTORY_LOCK:
        _INVENTORY_CACHE["timestamp"] = time.monotonic()
        _INVENTORY_CACHE["data"] = result
    return result


def get_cached_hosts_inventory(max_age=INVENTORY_CACHE_TTL):
    now = time.monotonic()
    with _INVENTORY_LOCK:
        cached = _INVENTORY_CACHE["data"]
        ts = _INVENTORY_CACHE["timestamp"]
    if cached is not None and (now - ts) < max_age:
        return cached
    if cached is not None:
        threading.Thread(target=get_hosts_inventory, daemon=True).start()
        return cached
    with _INVENTORY_PROBE_LOCK:
        now = time.monotonic()
        with _INVENTORY_LOCK:
            cached = _INVENTORY_CACHE["data"]
            ts = _INVENTORY_CACHE["timestamp"]
        if cached is not None and (now - ts) < max_age:
            return cached
        return get_hosts_inventory()


# ==============================================================================
# QoS CONFIGURATION & SCHEDULER HELPERS
# ==============================================================================
def _deep_copy_default_qos():
    return json.loads(json.dumps(DEFAULT_QOS_CONFIG))


def load_qos_config():
    cfg = _deep_copy_default_qos()
    if not os.path.exists(QOS_CONFIG_FILE):
        return cfg
    try:
        with open(QOS_CONFIG_FILE, "r", encoding="utf-8") as f:
            saved = json.load(f)
            if isinstance(saved, dict):
                for k in (
                    "active_mode",
                    "enable_tier_priority",
                    "enable_over_quota_borrowing",
                    "notify_client_on_queue",
                    "enable_overflow_fallback",
                    "queue_timeout_sec",
                    "max_global_queue_size",
                    "default_node_max_slots",
                ):
                    if k in saved:
                        cfg[k] = saved[k]
                if isinstance(saved.get("node_limits"), dict):
                    cfg["node_limits"].update(saved["node_limits"])
                if isinstance(saved.get("tier_policies"), dict):
                    for tid, tpol in saved["tier_policies"].items():
                        if tid in cfg["tier_policies"] and isinstance(tpol, dict):
                            cfg["tier_policies"][tid].update(tpol)
                        elif isinstance(tpol, dict):
                            cfg["tier_policies"][tid] = tpol
    except Exception as e:
        logging.warning(f"Failed to load QoS config: {e}")
    return cfg


def save_qos_config(new_cfg: dict) -> dict:
    current = load_qos_config()
    if not isinstance(new_cfg, dict):
        return current
    for k in (
        "active_mode",
        "enable_tier_priority",
        "enable_over_quota_borrowing",
        "notify_client_on_queue",
        "enable_overflow_fallback",
        "queue_timeout_sec",
        "max_global_queue_size",
        "default_node_max_slots",
    ):
        if k in new_cfg:
            current[k] = new_cfg[k]
    if isinstance(new_cfg.get("node_limits"), dict):
        for host_k, slots_v in new_cfg["node_limits"].items():
            try:
                current["node_limits"][str(host_k)] = max(1, int(slots_v))
            except Exception:
                pass
    if isinstance(new_cfg.get("tier_policies"), dict):
        for tid, tpol in new_cfg["tier_policies"].items():
            if not isinstance(tpol, dict):
                continue
            target = current["tier_policies"].setdefault(tid, {
                "tier_id": tid,
                "label": tid,
                "priority": 10,
                "max_concurrent": 2,
                "max_queue_size": 15,
                "queue_timeout_sec": 45,
                "saturation_policy": current["active_mode"],
                "fallback_model": "",
                "notify_client": True,
            })
            for field in (
                "label",
                "priority",
                "max_concurrent",
                "max_queue_size",
                "queue_timeout_sec",
                "saturation_policy",
                "fallback_model",
                "notify_client",
            ):
                if field in tpol:
                    target[field] = tpol[field]
    try:
        with open(QOS_CONFIG_FILE, "w", encoding="utf-8") as f:
            json.dump(current, f, indent=2)
    except Exception as e:
        logging.warning(f"Failed to save QoS config: {e}")
    with QOS_COND:
        QOS_COND.notify_all()
    return current


def _record_wait_sample_locked(tier_id: str, waited_ms: int):
    buf = QOS_WAIT_SAMPLES.setdefault(tier_id or "tier-basic", [])
    buf.append(max(0, int(waited_ms)))
    if len(buf) > 200:
        del buf[:-200]


def _dispatch_auth_notification(event_type: str, title: str, message: str, severity: str = "warning", metadata=None, debounce_sec: int = 120):
    """Best-effort debounced notification dispatch to ai-auth multi-channel notifications."""
    now = time.time()
    with _NOTIFY_LOCK:
        last = _NOTIFY_LAST_SENT.get(event_type, 0.0)
        if now - last < debounce_sec:
            return
        _NOTIFY_LAST_SENT[event_type] = now

    def _send():
        url = f"{AUTH_HOST.rstrip('/')}/auth/notifications/internal-dispatch"
        payload = json.dumps({
            "event_type": event_type,
            "title": title,
            "message": message,
            "severity": severity,
            "metadata": metadata or {},
        }).encode("utf-8")
        req = urllib.request.Request(
            url,
            data=payload,
            method="POST",
            headers={
                "Content-Type": "application/json",
                "X-Sarrera-Internal-Key": LITELLM_KEY,
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=2.5):
                pass
        except Exception as exc:
            logging.debug("Notification dispatch skipped (%s): %s", event_type, exc)

    threading.Thread(target=_send, daemon=True).start()


def _tier_is_starved_locked(tier_id: str, pools_cfg: dict) -> bool:
    """Returns True if tier_id currently uses fewer slots than its summed deserved quota."""
    total_deserved = 0
    for p in pools_cfg.get("pools") or []:
        q = (p.get("tier_quotas") or {}).get(tier_id) or {}
        total_deserved += int(q.get("deserved_slots", 0))
    if total_deserved <= 0:
        return False
    active_for_tier = sum(1 for r in ACTIVE_REQUESTS.values() if r.get("tier") == tier_id)
    return active_for_tier < total_deserved


def _sort_waiting_queue_locked(cfg: dict):
    """Sorts WAITING_QUEUE in-place honoring fair-share reclaim (starved > borrowing) and tier priority."""
    if not cfg.get("enable_tier_priority", True):
        WAITING_QUEUE.sort(key=lambda item: float(item.get("enqueued_at", 0.0)))
        return
    if cfg.get("enable_over_quota_borrowing", True):
        pools_cfg = pools_analytics.load_pools_config()
        starved_cache = {}
        def _sort_key(item):
            tid = item.get("tier", "tier-basic")
            if tid not in starved_cache:
                starved_cache[tid] = 1 if _tier_is_starved_locked(tid, pools_cfg) else 0
            return (-starved_cache[tid], -int(item.get("priority", 10)), float(item.get("enqueued_at", 0.0)))
        WAITING_QUEUE.sort(key=_sort_key)
    else:
        WAITING_QUEUE.sort(key=lambda item: (-int(item.get("priority", 10)), float(item.get("enqueued_at", 0.0))))
        WAITING_QUEUE.sort(key=lambda item: float(item.get("enqueued_at", 0.0)))


def _record_qos_history_locked(entry: dict):
    QOS_HISTORY.insert(0, entry)
    if len(QOS_HISTORY) > 40:
        del QOS_HISTORY[40:]


def _resolve_tier_from_key_or_model(auth_header: str, explicit_tier: str, model_name: str) -> tuple:
    """Returns (tier_id, user_label) based on header, LiteLLM key lookup, or model name."""
    ident = _resolve_request_identity(
        auth_header=auth_header,
        explicit_tier=explicit_tier,
        model_name=model_name,
    )
    return ident["tier_id"], ident["user_id"] or ident["user_email"] or "client"


def _resolve_request_identity(
    auth_header: str = "",
    explicit_tier: str = "",
    model_name: str = "",
    headers=None,
) -> dict:
    """
    Resolves (tier_id, user_id, user_email, groups) from:
      1. Trusted SSO / client headers (X-User-Email, X-Sarrera-User, X-User-Groups)
      2. LiteLLM Virtual API Key (/key/info + /user/info, cached 60s)
      3. Model name tier fallback
    """
    hdr_user = ""
    hdr_email = ""
    hdr_groups = []
    if headers is not None:
        hdr_email = (headers.get("X-User-Email") or "").strip()
        hdr_user = (headers.get("X-Sarrera-User") or headers.get("X-OpenWebUI-User-Id") or hdr_email).strip()
        raw_grps = (headers.get("X-User-Groups") or headers.get("X-Sarrera-Groups") or "").strip()
        if raw_grps:
            hdr_groups = [g.strip() for g in raw_grps.split(",") if g.strip()]

    token = ""
    if auth_header and auth_header.lower().startswith("bearer "):
        token = auth_header[7:].strip()

    tier = explicit_tier if explicit_tier in ("tier-premium", "tier-standard", "tier-basic") else ""
    user_id = hdr_user
    user_email = hdr_email
    groups = list(hdr_groups)
    allowed_models = []

    if token and token != LITELLM_KEY:
        now = time.monotonic()
        with _KEY_CACHE_LOCK:
            cached = _KEY_TIER_CACHE.get(token)
        if cached and (now - cached["ts"]) < 60.0:
            tier = tier or cached.get("tier", "")
            user_id = user_id or cached.get("user", "")
            user_email = user_email or cached.get("email", "")
            allowed_models = list(cached.get("allowed_models") or [])
            for g in cached.get("groups") or []:
                if g not in groups:
                    groups.append(g)
        else:
            try:
                url = f"{LITELLM_HOST.rstrip('/')}/key/info?key={token}"
                req = urllib.request.Request(url)
                req.add_header("Authorization", f"Bearer {LITELLM_KEY}")
                with urllib.request.urlopen(req, timeout=2.0) as resp:
                    data = json.loads(resp.read().decode("utf-8") or "{}")
                    info = data.get("info") or data
                    team_id = str(info.get("team_id") or "").strip()
                    resolved_uid = str(info.get("user_id") or info.get("key_alias") or "").strip()
                    resolved_models = [str(m).strip() for m in (info.get("models") or []) if str(m).strip()]
                    meta = info.get("metadata") or {}
                    resolved_email = str(meta.get("user_email") or meta.get("email") or "").strip()
                    resolved_groups = []
                    if team_id and not team_id.startswith("tier-"):
                        resolved_groups.append(team_id)
                    for gk in ("group_id", "group", "department"):
                        gv = str(meta.get(gk) or "").strip()
                        if gv and gv not in resolved_groups:
                            resolved_groups.append(gv)
                    if isinstance(meta.get("groups"), list):
                        for gv in meta["groups"]:
                            s = str(gv).strip()
                            if s and s not in resolved_groups:
                                resolved_groups.append(s)

                    # Also enrich with LiteLLM /user/info to obtain user email & group memberships
                    if resolved_uid:
                        try:
                            u_url = f"{LITELLM_HOST.rstrip('/')}/user/info?user_id={urllib.request.quote(resolved_uid)}"
                            u_req = urllib.request.Request(u_url)
                            u_req.add_header("Authorization", f"Bearer {LITELLM_KEY}")
                            with urllib.request.urlopen(u_req, timeout=1.5) as u_resp:
                                u_data = json.loads(u_resp.read().decode("utf-8") or "{}")
                                u_info = u_data.get("user_info") or u_data
                                if not resolved_email:
                                    resolved_email = str(u_info.get("user_email") or "").strip()
                                for t in (u_info.get("teams") or u_data.get("teams") or []):
                                    tid = t.get("team_id") if isinstance(t, dict) else str(t)
                                    tid = str(tid or "").strip()
                                    if tid and tid not in resolved_groups:
                                        resolved_groups.append(tid)
                        except Exception:
                            pass

                    resolved_tier = team_id if team_id in ("tier-premium", "tier-standard", "tier-basic") else ""
                    if not resolved_tier:
                        mt = str(meta.get("tier") or meta.get("team_id") or "").strip()
                        if mt in ("tier-premium", "tier-standard", "tier-basic"):
                            resolved_tier = mt

                    with _KEY_CACHE_LOCK:
                        _KEY_TIER_CACHE[token] = {
                            "tier": resolved_tier,
                            "user": resolved_uid or "api-client",
                            "email": resolved_email,
                            "groups": resolved_groups,
                            "allowed_models": resolved_models,
                            "ts": now,
                        }
                    tier = tier or resolved_tier
                    user_id = user_id or resolved_uid
                    user_email = user_email or resolved_email
                    allowed_models = resolved_models
                    for g in resolved_groups:
                        if g not in groups:
                            groups.append(g)
            except Exception:
                pass

    if not tier:
        m_lower = (model_name or "").lower()
        if m_lower in ("", "auto", "sarrera-auto"):
            tier = "tier-standard" if (token == LITELLM_KEY or hdr_user) else "tier-basic"
        elif "premium" in m_lower or "32b" in m_lower or "r1" in m_lower:
            tier = "tier-premium"
        elif "standard" in m_lower or "14b" in m_lower:
            tier = "tier-standard"
        else:
            tier = "tier-basic"

    return {
        "tier_id": tier,
        "user_id": user_id or ("admin/gateway" if token == LITELLM_KEY else "client"),
        "user_email": user_email,
        "groups": groups,
        "allowed_models": allowed_models,
    }


def _forward_dlp_siem_event(event: dict):
    """Non-blocking forward of DLP Guardrails events into Sarrera Auth SHA-256 SIEM chain."""
    def _send():
        try:
            decision = str(event.get("decision") or "audit").upper()
            event_type = {
                "BLOCK": "DLP_PROMPT_BLOCKED",
                "REDACT": "DLP_PROMPT_REDACTED",
                "AUDIT": "DLP_PROMPT_AUDIT",
            }.get(decision, "DLP_GUARDRAIL_EVENT")
            sev = 8 if decision == "BLOCK" else (6 if decision == "REDACT" else 4)
            payload = json.dumps({
                "event_type": event_type,
                "severity": sev,
                "actor": event.get("actor") or "anonymous",
                "source_ip": event.get("source_ip") or "127.0.0.1",
                "target": event.get("model") or "llm-gateway",
                "outcome": decision,
                "framework": "RGPD Art.32 / OWASP LLM02 / ENS / NIS2",
                "detail": (
                    f"Guardrails {decision} [{event.get('scope_label', 'global')}] "
                    f"rules={','.join(event.get('triggered_rules') or [])} "
                    f"matches={event.get('findings_count', 0)}"
                ),
                "details": {
                    "scope_type": event.get("scope_type"),
                    "scope_label": event.get("scope_label"),
                    "groups": event.get("groups") or [],
                    "triggered_rules": event.get("triggered_rules") or [],
                    "findings_count": event.get("findings_count", 0),
                    "masked_previews": event.get("previews") or [],
                },
            }).encode("utf-8")
            req = urllib.request.Request(
                f"{AUTH_HOST.rstrip('/')}/auth/compliance/internal-event",
                data=payload,
                method="POST",
            )
            req.add_header("Content-Type", "application/json")
            req.add_header("X-Sarrera-Internal-Key", LITELLM_KEY)
            with urllib.request.urlopen(req, timeout=2.0):
                pass
        except Exception:
            pass

    threading.Thread(target=_send, daemon=True).start()


def _find_candidate_hosts_for_model(model_name: str, inv_hosts: list) -> list:
    """Returns list of reachable host dicts that serve model_name (or all reachable worker hosts if generic)."""
    reachable = [h for h in inv_hosts if h.get("reachable")]
    if not reachable:
        return inv_hosts
    matched = []
    for h in reachable:
        routes = h.get("litellm_routes") or []
        installed = h.get("models") or []
        if any(r.get("model_name") == model_name or r.get("backend_model") == model_name for r in routes):
            matched.append(h)
        elif (
            model_name in installed
            or ((model_name.startswith("ollama/") or model_name.startswith("openai/")) and model_name.split("/", 1)[1] in installed)
        ):
            matched.append(h)
    if matched:
        return matched
    # Prefer worker nodes (node-2, node-3) before control-plane if no exact route match
    workers = [h for h in reachable if h.get("role") != "control-plane"]
    return workers if workers else reachable


def _pick_free_host_locked(candidates: list, cfg: dict, tier_id: str) -> dict:
    """Checks if both tier concurrency and at least one candidate host have a free slot. Returns host dict or None."""
    tier_pol = (cfg.get("tier_policies") or {}).get(tier_id) or {}
    tier_max = int(tier_pol.get("max_concurrent", 4))
    tier_active = sum(1 for r in ACTIVE_REQUESTS.values() if r.get("tier") == tier_id)
    if tier_active >= tier_max:
        return None

    node_limits = cfg.get("node_limits") or {}
    default_slots = int(cfg.get("default_node_max_slots", 2))

    best_host = None
    best_ratio = 999.0
    for h in candidates:
        host_ip = h.get("host", "")
        max_slots = int(node_limits.get(host_ip, default_slots))
        active_on_host = sum(1 for r in ACTIVE_REQUESTS.values() if r.get("target_host") == host_ip)
        if active_on_host < max_slots:
            ratio = active_on_host / float(max(1, max_slots))
            if ratio < best_ratio:
                best_ratio = ratio
                best_host = h
    return best_host


def get_qos_status_snapshot():
    """Builds the real-time Capacity, Active Slots, Priority Queue, and Tier QoS snapshot."""
    cfg = load_qos_config()
    inv = get_cached_hosts_inventory()
    inv_hosts = inv.get("hosts") or []
    now = time.time()

    node_limits = cfg.get("node_limits") or {}
    default_slots = int(cfg.get("default_node_max_slots", 2))

    with QOS_COND:
        _sort_waiting_queue_locked(cfg)
        active_list = []
        for req_id, r in ACTIVE_REQUESTS.items():
            active_list.append({
                "id": req_id,
                "tier": r.get("tier", "tier-basic"),
                "model": r.get("model", ""),
                "node_name": r.get("node_name", ""),
                "target_host": r.get("target_host", ""),
                "user": r.get("user", "client"),
                "elapsed_seconds": round(max(0.0, now - float(r.get("started_at", now))), 1),
                "overflowed_from": r.get("overflowed_from"),
                "is_simulated": bool(r.get("is_simulated", False)),
            })

        queue_list = []
        for idx, q in enumerate(WAITING_QUEUE):
            queue_list.append({
                "id": q.get("id", ""),
                "position": idx + 1,
                "tier": q.get("tier", "tier-basic"),
                "priority": int(q.get("priority", 10)),
                "model": q.get("model", ""),
                "user": q.get("user", "client"),
                "wait_seconds": round(max(0.0, now - float(q.get("enqueued_at", now))), 1),
                "policy": q.get("policy", cfg.get("active_mode", "queue_notify")),
                "notify_client": bool(q.get("notify_client", True)),
                "is_simulated": bool(q.get("is_simulated", False)),
            })

        history_snapshot = list(QOS_HISTORY[:25])
        counters_snapshot = json.loads(json.dumps(QOS_COUNTERS))

    nodes_capacity = []
    total_capacity_slots = 0
    total_active_slots = 0
    total_rpm_capacity = 0
    reachable_nodes = 0

    for h in inv_hosts:
        host_ip = h.get("host", "")
        reachable = bool(h.get("reachable", False))
        if reachable:
            reachable_nodes += 1
        max_slots = int(node_limits.get(host_ip, default_slots))
        host_active_reqs = [r for r in active_list if r.get("target_host") == host_ip]
        active_slots = len(host_active_reqs)
        running_models = h.get("running_models") or []
        routes = h.get("litellm_routes") or []
        host_rpm = sum(int(rt.get("rpm") or 0) for rt in routes)
        total_rpm_capacity += host_rpm

        if reachable:
            total_capacity_slots += max_slots
            total_active_slots += min(active_slots, max_slots)

        util_pct = round(min(100.0, (active_slots / float(max(1, max_slots))) * 100.0), 1) if reachable else 0.0
        if not reachable:
            node_status = "offline"
        elif active_slots >= max_slots:
            node_status = "saturated"
        elif util_pct >= 65.0:
            node_status = "busy"
        else:
            node_status = "available"

        nodes_capacity.append({
            "host": host_ip,
            "node_name": h.get("node_name", host_ip),
            "role": h.get("role", "worker-node"),
            "reachable": reachable,
            "latency_ms": h.get("latency_ms"),
            "active_slots": active_slots,
            "max_slots": max_slots,
            "free_slots": max(0, max_slots - active_slots) if reachable else 0,
            "utilization_percent": util_pct,
            "status": node_status,
            "rpm_capacity": host_rpm,
            "running_models": running_models,
            "installed_models_count": len(h.get("models") or []),
            "routes": routes,
            "active_requests_detail": host_active_reqs,
        })

    tiers_capacity = []
    tier_policies = cfg.get("tier_policies") or {}
    for tid in ("tier-premium", "tier-standard", "tier-basic"):
        tpol = tier_policies.get(tid) or {}
        max_conc = int(tpol.get("max_concurrent", 4))
        max_q = int(tpol.get("max_queue_size", 20))
        act_t = sum(1 for r in active_list if r.get("tier") == tid)
        q_t = sum(1 for q in queue_list if q.get("tier") == tid)
        util_t = round(min(100.0, (act_t / float(max(1, max_conc))) * 100.0), 1)
        t_stats = (counters_snapshot.get("by_tier") or {}).get(tid) or {
            "completed": 0, "queued": 0, "overflowed": 0, "rejected": 0
        }
        tiers_capacity.append({
            "tier_id": tid,
            "label": tpol.get("label", tid),
            "priority": int(tpol.get("priority", 10)),
            "active_requests": act_t,
            "max_concurrent": max_conc,
            "free_slots": max(0, max_conc - act_t),
            "utilization_percent": util_t,
            "queued_requests": q_t,
            "max_queue_size": max_q,
            "saturation_policy": tpol.get("saturation_policy", cfg.get("active_mode", "queue_notify")),
            "fallback_model": tpol.get("fallback_model", ""),
            "notify_client": bool(tpol.get("notify_client", True)),
            "queue_timeout_sec": int(tpol.get("queue_timeout_sec", 60)),
            "stats": t_stats,
        })

    global_util = (
        round(min(100.0, (len(active_list) / float(max(1, total_capacity_slots))) * 100.0), 1)
        if total_capacity_slots > 0
        else 0.0
    )
    if global_util >= 100.0 or len(queue_list) > 0:
        cluster_status = "saturated_queuing"
    elif global_util >= 70.0:
        cluster_status = "high_load"
    else:
        cluster_status = "optimal"

    completed_cnt = max(1, int(counters_snapshot.get("queued_count", 0)))
    avg_wait_ms = int(counters_snapshot.get("total_wait_ms", 0) / completed_cnt) if counters_snapshot.get("queued_count", 0) > 0 else 0

    return {
        "timestamp": int(now),
        "config": cfg,
        "cluster": {
            "total_capacity_slots": total_capacity_slots,
            "total_active_slots": len(active_list),
            "free_capacity_slots": max(0, total_capacity_slots - len(active_list)),
            "global_utilization_percent": global_util,
            "total_queued": len(queue_list),
            "max_global_queue_size": int(cfg.get("max_global_queue_size", 40)),
            "total_rpm_capacity": total_rpm_capacity,
            "reachable_nodes": reachable_nodes,
            "total_nodes": len(inv_hosts),
            "status": cluster_status,
            "avg_queue_wait_ms": avg_wait_ms,
        },
        "nodes": nodes_capacity,
        "tiers": tiers_capacity,
        "queue": queue_list,
        "active_requests": active_list,
        "recent_history": history_snapshot,
        "counters": counters_snapshot,
    }


def _run_simulated_request(tier_id: str, model_name: str, user_label: str, duration_sec: float):
    """Executes a simulated request through the exact Sarrera QoS Priority Scheduler & Slot allocator."""
    cfg = load_qos_config()
    inv = get_cached_hosts_inventory()
    inv_hosts = inv.get("hosts") or []
    tpol = (cfg.get("tier_policies") or {}).get(tier_id) or {}
    priority = int(tpol.get("priority", 10))
    policy = tpol.get("saturation_policy") or cfg.get("active_mode", "queue_notify")
    notify_client = bool(cfg.get("notify_client_on_queue", True) and tpol.get("notify_client", True))
    enable_overflow = bool(cfg.get("enable_overflow_fallback", True) or policy == "overflow_fallback")
    fallback_model = (tpol.get("fallback_model") or "").strip()
    timeout_sec = float(tpol.get("queue_timeout_sec") or cfg.get("queue_timeout_sec") or 60)

    req_id = f"qos-{secrets.token_hex(3)}"
    enqueued_at = time.time()
    candidates = _find_candidate_hosts_for_model(model_name, inv_hosts)

    with QOS_COND:
        QOS_COUNTERS["total_requests"] += 1
        tier_Counters = QOS_COUNTERS["by_tier"].setdefault(
            tier_id, {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0}
        )

        chosen_host = _pick_free_host_locked(candidates, cfg, tier_id)
        overflowed_from = None

        if chosen_host is None and enable_overflow and fallback_model and fallback_model != model_name:
            fb_candidates = _find_candidate_hosts_for_model(fallback_model, inv_hosts)
            fb_host = _pick_free_host_locked(fb_candidates, cfg, tier_id)
            if fb_host is not None:
                chosen_host = fb_host
                overflowed_from = model_name
                model_name = fallback_model
                QOS_COUNTERS["overflow_count"] += 1
                tier_Counters["overflowed"] += 1

        if chosen_host is None and policy == "fast_reject_429":
            QOS_COUNTERS["rejected_429_count"] += 1
            tier_Counters["rejected"] += 1
            _record_qos_history_locked({
                "id": req_id,
                "tier": tier_id,
                "model": model_name,
                "node_name": "-",
                "target_host": "-",
                "user": user_label,
                "status": "rejected_429",
                "waited_ms": 0,
                "duration_ms": 0,
                "policy_applied": "fast_reject_429",
                "overflow_used": False,
                "client_notified": True,
                "timestamp": int(time.time()),
            })
            return

        waited_ms = 0
        was_queued = False
        if chosen_host is None:
            # Must enqueue
            max_q = int(cfg.get("max_global_queue_size", 40))
            if len(WAITING_QUEUE) >= max_q:
                QOS_COUNTERS["rejected_429_count"] += 1
                tier_Counters["rejected"] += 1
                _record_qos_history_locked({
                    "id": req_id,
                    "tier": tier_id,
                    "model": model_name,
                    "node_name": "-",
                    "target_host": "-",
                    "user": user_label,
                    "status": "queue_full_429",
                    "waited_ms": 0,
                    "duration_ms": 0,
                    "policy_applied": policy,
                    "overflow_used": False,
                    "client_notified": True,
                    "timestamp": int(time.time()),
                })
                return

            was_queued = True
            QOS_COUNTERS["queued_count"] += 1
            tier_Counters["queued"] += 1
            if notify_client:
                QOS_COUNTERS["notified_count"] += 1

            q_item = {
                "id": req_id,
                "tier": tier_id,
                "priority": priority,
                "model": model_name,
                "user": user_label,
                "enqueued_at": enqueued_at,
                "policy": policy,
                "notify_client": notify_client,
                "is_simulated": True,
            }
            WAITING_QUEUE.append(q_item)
            _sort_waiting_queue_locked(cfg)

            while True:
                if q_item not in WAITING_QUEUE:
                    # Cleared by admin
                    return
                elapsed_wait = time.time() - enqueued_at
                if elapsed_wait >= timeout_sec:
                    WAITING_QUEUE.remove(q_item)
                    QOS_COUNTERS["timeout_count"] += 1
                    _record_qos_history_locked({
                        "id": req_id,
                        "tier": tier_id,
                        "model": model_name,
                        "node_name": "-",
                        "target_host": "-",
                        "user": user_label,
                        "status": "timeout",
                        "waited_ms": int(elapsed_wait * 1000),
                        "duration_ms": 0,
                        "policy_applied": policy,
                        "overflow_used": False,
                        "client_notified": notify_client,
                        "timestamp": int(time.time()),
                    })
                    return

                cfg = load_qos_config()
                _sort_waiting_queue_locked(cfg)
                # Only the highest-priority waiting request for a free host can claim the slot
                if WAITING_QUEUE and WAITING_QUEUE[0]["id"] == req_id:
                    chosen_host = _pick_free_host_locked(candidates, cfg, tier_id)
                    if chosen_host is not None:
                        WAITING_QUEUE.remove(q_item)
                        break
                QOS_COND.wait(timeout=0.5)

            waited_ms = int((time.time() - enqueued_at) * 1000)
            QOS_COUNTERS["total_wait_ms"] += waited_ms

        started_at = time.time()
        ACTIVE_REQUESTS[req_id] = {
            "id": req_id,
            "tier": tier_id,
            "model": model_name,
            "node_name": chosen_host.get("node_name", chosen_host.get("host", "worker")),
            "target_host": chosen_host.get("host", ""),
            "user": user_label,
            "started_at": started_at,
            "overflowed_from": overflowed_from,
            "is_simulated": True,
        }

    # Simulate inference execution outside the lock
    try:
        step = 0.25
        slept = 0.0
        while slept < duration_sec:
            with QOS_COND:
                if req_id not in ACTIVE_REQUESTS:
                    return
            time.sleep(step)
            slept += step
    finally:
        with QOS_COND:
            removed = ACTIVE_REQUESTS.pop(req_id, None)
            if removed is not None:
                QOS_COUNTERS["completed"] += 1
                QOS_COUNTERS["by_tier"].setdefault(
                    tier_id, {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0}
                )["completed"] += 1
                _record_qos_history_locked({
                    "id": req_id,
                    "tier": tier_id,
                    "model": model_name,
                    "node_name": removed.get("node_name", ""),
                    "target_host": removed.get("target_host", ""),
                    "user": user_label,
                    "status": "completed",
                    "waited_ms": waited_ms,
                    "duration_ms": int((time.time() - started_at) * 1000),
                    "policy_applied": "overflow_fallback" if overflowed_from else (policy if was_queued else "direct"),
                    "overflow_used": bool(overflowed_from),
                    "client_notified": bool(was_queued and notify_client),
                    "timestamp": int(time.time()),
                })
            QOS_COND.notify_all()


def _run_background_pull(host: str, api_base: str, model_name: str):
    key = f"{host}|{model_name}"
    with PULLS_LOCK:
        ACTIVE_PULLS[key] = {
            "host": host,
            "model": model_name,
            "status": "starting",
            "percent": 0,
            "updated_at": int(time.time()),
        }

    url = f"{resolve_ollama_action_url(api_base)}/api/pull"
    payload = json.dumps({"name": model_name, "stream": True}).encode("utf-8")
    req = urllib.request.Request(url, data=payload, method="POST")
    req.add_header("Content-Type", "application/json")

    try:
        with urllib.request.urlopen(req, timeout=600) as resp:
            for raw_line in resp:
                line = raw_line.decode("utf-8", errors="ignore").strip()
                if not line:
                    continue
                try:
                    evt = json.loads(line)
                except Exception:
                    continue
                status_text = evt.get("status", "downloading")
                total = evt.get("total") or 0
                completed = evt.get("completed") or 0
                pct = int((completed / total) * 100) if total > 0 else 0
                if status_text == "success":
                    pct = 100
                with PULLS_LOCK:
                    ACTIVE_PULLS[key] = {
                        "host": host,
                        "model": model_name,
                        "status": status_text,
                        "percent": pct,
                        "completed": completed,
                        "total": total,
                        "updated_at": int(time.time()),
                    }
    except Exception as e:
        logging.error(f"Pull failed on {host} for {model_name}: {e}")
        with PULLS_LOCK:
            ACTIVE_PULLS[key] = {
                "host": host,
                "model": model_name,
                "status": f"error: {e}",
                "percent": 0,
                "updated_at": int(time.time()),
            }


class PrometheusDiscoveryHandler(BaseHTTPRequestHandler):
    def _send_json(self, status_code, data, extra_headers=None):
        payload = json.dumps(data).encode("utf-8")
        try:
            self.send_response(status_code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            if extra_headers:
                for hk, hv in extra_headers.items():
                    self.send_header(hk, hv)
            self.end_headers()
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _read_json_body(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length <= 0:
            return {}
        raw = self.rfile.read(length).decode("utf-8")
        return json.loads(raw) if raw else {}

    def _emit_sse_delta(self, req_id: str, model_name: str, text: str):
        chunk = {
            "id": f"chatcmpl-{req_id}",
            "object": "chat.completion.chunk",
            "created": int(time.time()),
            "model": model_name,
            "choices": [
                {
                    "index": 0,
                    "delta": {"content": text},
                    "finish_reason": None,
                }
            ],
        }
        line = f"data: {json.dumps(chunk, ensure_ascii=False)}\n\n".encode("utf-8")
        self.wfile.write(line)
        self.wfile.flush()

    def _client_source_ip(self) -> str:
        xff = (self.headers.get("X-Forwarded-For") or "").split(",")[0].strip()
        return xff or (self.headers.get("X-Real-IP") or "").strip() or self.client_address[0]

    def _proxy_v1_agent_chat(self, body: dict, auth_header: str, ident: dict, gr: dict):
        """Delegates `agent/<slug>` OpenAI /v1/chat/completions traffic to ai-agents after Guardrails DLP."""
        upstream_url = f"{AGENTS_HOST}/v1/chat/completions"
        payload_bytes = json.dumps(body).encode("utf-8")
        up_req = urllib.request.Request(upstream_url, data=payload_bytes, method="POST")
        up_req.add_header("Content-Type", "application/json")
        up_req.add_header("Authorization", auth_header if auth_header else f"Bearer {LITELLM_KEY}")
        if ident.get("user_email") or ident.get("user_id"):
            up_req.add_header("X-User-Email", str(ident.get("user_email") or ident.get("user_id")))
        if ident.get("groups"):
            up_req.add_header("X-User-Groups", ",".join(str(g) for g in ident["groups"]))

        try:
            with urllib.request.urlopen(up_req, timeout=120) as up_resp:
                ctype = up_resp.headers.get("Content-Type", "application/json")
                self.send_response(up_resp.status)
                self.send_header("Content-Type", ctype)
                self.send_header("X-Sarrera-Agent-Substrate", "true")
                self.send_header("X-Sarrera-Guardrails-Action", gr["decision"])
                self.send_header("X-Sarrera-Guardrails-Scope", gr["scope_type"])
                if "text/event-stream" in ctype.lower():
                    self.send_header("Cache-Control", "no-cache")
                    self.end_headers()
                    while True:
                        chunk = up_resp.read(4096)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        self.wfile.flush()
                else:
                    raw = up_resp.read()
                    self.send_header("Content-Length", str(len(raw)))
                    self.end_headers()
                    self.wfile.write(raw)
        except urllib.error.HTTPError as he:
            err_body = he.read()
            self.send_response(he.code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(err_body)))
            self.end_headers()
            self.wfile.write(err_body)
        except Exception as exc:
            self._send_json(502, {"error": {"message": f"Agent Substrate upstream error: {exc}"}})

    def _proxy_v1_get_to_litellm(self):
        """Transparently proxies GET /v1/* (e.g. /v1/models) to LiteLLM and injects virtual `sarrera-auto` model when enabled."""
        upstream_url = f"{LITELLM_HOST.rstrip('/')}{self.path}"
        up_req = urllib.request.Request(upstream_url, method="GET")
        auth_header = self.headers.get("Authorization", "")
        up_req.add_header("Authorization", auth_header if auth_header else f"Bearer {LITELLM_KEY}")
        req_path = urlparse(self.path).path.rstrip("/")
        try:
            with urllib.request.urlopen(up_req, timeout=30) as up_resp:
                raw = up_resp.read()
                if req_path == "/v1/models":
                    try:
                        parsed = json.loads(raw.decode("utf-8") or "{}")
                        if isinstance(parsed, dict) and isinstance(parsed.get("data"), list):
                            existing_ids = {str(item.get("id") or "") for item in parsed["data"] if isinstance(item, dict)}
                            rcfg = smart_router.load_router_config()
                            if rcfg.get("enabled", True) and rcfg.get("expose_virtual_model", True):
                                vm_id = str(rcfg.get("virtual_model_id") or "sarrera-auto").strip()
                                if vm_id and vm_id not in existing_ids:
                                    parsed["data"].insert(0, {
                                        "id": vm_id,
                                        "object": "model",
                                        "created": int(time.time()),
                                        "owned_by": "sarrera-smart-router",
                                    })
                                    existing_ids.add(vm_id)
                            # Expose governed Sarrera Agents (`agent/<slug>`) in Open WebUI & IDEs
                            if AGENTS_HOST:
                                try:
                                    ag_req = urllib.request.Request(f"{AGENTS_HOST}/v1/models", method="GET")
                                    with urllib.request.urlopen(ag_req, timeout=1.5) as ag_resp:
                                        ag_data = json.loads(ag_resp.read().decode("utf-8") or "{}")
                                        for item in (ag_data.get("data") or []):
                                            if isinstance(item, dict) and item.get("id") and item["id"] not in existing_ids:
                                                parsed["data"].append(item)
                                                existing_ids.add(item["id"])
                                except Exception:
                                    pass
                            raw = json.dumps(parsed).encode("utf-8")
                    except Exception:
                        pass
                self.send_response(up_resp.status)
                self.send_header("Content-Type", up_resp.headers.get("Content-Type", "application/json"))
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
        except urllib.error.HTTPError as he:
            err_body = he.read()
            self.send_response(he.code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(err_body)))
            self.end_headers()
            self.wfile.write(err_body)
        except Exception as e:
            self._send_json(502, {"error": {"message": f"Upstream LiteLLM proxy error: {e}"}})

    def _handle_v1_guardrails_only_proxy(self, path: str, body: dict):
        """Evaluates Guardrails DLP for /v1/embeddings & /v1/responses before proxying to LiteLLM."""
        model_name = str(body.get("model") or "embedding").strip()
        auth_header = self.headers.get("Authorization", "")
        explicit_tier = self.headers.get("X-Sarrera-Tier", "").strip()
        ident = _resolve_request_identity(
            auth_header=auth_header,
            explicit_tier=explicit_tier,
            model_name=model_name,
            headers=self.headers,
        )
        gr = guardrails.evaluate_inference_request(
            body=body,
            user_id=ident["user_id"],
            user_email=ident["user_email"],
            groups=ident["groups"],
            model=model_name,
            source_ip=self._client_source_ip(),
            record_stats=True,
            siem_callback=_forward_dlp_siem_event,
        )
        if gr["decision"] == "block":
            self._send_json(
                400,
                {
                    "error": {
                        "message": gr["block_message"],
                        "type": "guardrails_violation",
                        "code": "sarrera_guardrails_blocked",
                        "scope": gr["scope_label"],
                        "rules": gr["triggered_rules"],
                    }
                },
                extra_headers={
                    "X-Sarrera-Guardrails-Action": "block",
                    "X-Sarrera-Guardrails-Scope": gr["scope_type"],
                    "X-Sarrera-Guardrails-Rules": ",".join(gr["triggered_rules"]),
                },
            )
            return
        if gr["decision"] == "redact":
            body = gr["modified_body"]

        upstream_url = f"{LITELLM_HOST.rstrip('/')}{path}"
        payload_bytes = json.dumps(body).encode("utf-8")
        up_req = urllib.request.Request(upstream_url, data=payload_bytes, method="POST")
        up_req.add_header("Content-Type", "application/json")
        up_req.add_header("Authorization", auth_header if auth_header else f"Bearer {LITELLM_KEY}")
        try:
            with urllib.request.urlopen(up_req, timeout=120) as up_resp:
                raw = up_resp.read()
                self.send_response(up_resp.status)
                self.send_header("Content-Type", up_resp.headers.get("Content-Type", "application/json"))
                self.send_header("Content-Length", str(len(raw)))
                self.send_header("X-Sarrera-Guardrails-Action", gr["decision"])
                self.send_header("X-Sarrera-Guardrails-Scope", gr["scope_type"])
                self.end_headers()
                self.wfile.write(raw)
        except urllib.error.HTTPError as he:
            err_body = he.read()
            self.send_response(he.code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(err_body)))
            self.end_headers()
            self.wfile.write(err_body)
        except Exception as e:
            self._send_json(502, {"error": {"message": f"Upstream inference error: {e}"}})

    def _handle_v1_qos_inference(self, path: str, body: dict):
        """
        OpenAI-compatible /v1/chat/completions & /v1/completions Guardrails + QoS Gatekeeper.
        1. Enforces Sarrera Guardrails & DLP policy (Global override > User > Group) BEFORE
           allocating GPU slots or sending data to LiteLLM/Langfuse/Ollama.
        2. Enforces node & tier capacity slots, priority queueing, overflow fallback,
           and real-time SSE queue notifications to the end client.
        """
        cfg = load_qos_config()
        inv = get_cached_hosts_inventory()
        inv_hosts = inv.get("hosts") or []

        model_name = str(body.get("model") or "basic-coder").strip()
        is_stream = bool(body.get("stream", False))
        auth_header = self.headers.get("Authorization", "")
        explicit_tier = self.headers.get("X-Sarrera-Tier", "").strip()
        ident = _resolve_request_identity(
            auth_header=auth_header,
            explicit_tier=explicit_tier,
            model_name=model_name,
            headers=self.headers,
        )
        tier_id = ident["tier_id"]
        user_label = ident["user_id"] or ident["user_email"] or "client"

        # Step 0.5: Sarrera 3-Layer Governance Policy Enforcement (Rules / Defaults / Imposed Assets)
        policy_allowed, policy_out, policy_actions = governance_policies.apply_policy_to_inference_request(
            req_body=body,
            user_id=ident["user_id"],
            group_ids=ident["groups"],
            tier_id=tier_id,
        )
        if not policy_allowed:
            _dispatch_auth_notification(
                "policy_violation",
                "Governance Policy Block",
                f"User {user_label} blocked by 3-layer policy: {policy_actions}",
                severity="warning",
                metadata={"user": user_label, "tier": tier_id, "actions": policy_actions},
            )
            self._send_json(
                403,
                policy_out,
                extra_headers={"X-Sarrera-Policy-Applied": ",".join(policy_actions)},
            )
            return
        body = policy_out
        if body.get("model"):
            model_name = str(body["model"]).strip()

        # Step 1: Sarrera Guardrails & DLP Pre-Inference Inspection
        gr = guardrails.evaluate_inference_request(
            body=body,
            user_id=ident["user_id"],
            user_email=ident["user_email"],
            groups=ident["groups"],
            model=model_name,
            source_ip=self._client_source_ip(),
            record_stats=True,
            siem_callback=_forward_dlp_siem_event,
        )
        if gr["decision"] == "block":
            _dispatch_auth_notification(
                "dlp_block",
                "Guardrails DLP Block",
                f"Blocked prompt from {user_label} (rules: {', '.join(gr['triggered_rules'])})",
                severity="warning",
                metadata={"user": user_label, "rules": gr["triggered_rules"], "scope": gr["scope_type"]},
            )
            self._send_json(
                400,
                {
                    "error": {
                        "message": gr["block_message"],
                        "type": "guardrails_violation",
                        "code": "sarrera_guardrails_blocked",
                        "scope": gr["scope_label"],
                        "rules": gr["triggered_rules"],
                    }
                },
                extra_headers={
                    "X-Sarrera-Guardrails-Action": "block",
                    "X-Sarrera-Guardrails-Scope": gr["scope_type"],
                    "X-Sarrera-Guardrails-Rules": ",".join(gr["triggered_rules"]),
                },
            )
            return

        guardrails_redacted = False
        if gr["decision"] == "redact":
            body = gr["modified_body"]
            guardrails_redacted = True

        # Step 1.5: Delegate `agent/<slug>` requests directly to Sarrera Agent Substrate
        if model_name.startswith("agent/") and AGENTS_HOST:
            return self._proxy_v1_agent_chat(body, auth_header, ident, gr)

        # Step 2: Sarrera Smart Model Router (Classification / Load-Balance / Override)
        session_id = (self.headers.get("X-Sarrera-Session-Id") or body.get("session_id") or "").strip()
        with QOS_COND:
            active_snapshot = list(ACTIVE_REQUESTS.values())
        route_res = smart_router.route_inference_request(
            body=body,
            requested_model=model_name,
            tier_id=tier_id,
            user_id=ident["user_id"],
            user_email=ident["user_email"],
            groups=ident["groups"],
            allowed_models=ident.get("allowed_models") or [],
            litellm_models=get_cached_litellm_models(),
            inv_hosts=inv_hosts,
            active_requests=active_snapshot,
            qos_config=cfg,
            litellm_host=LITELLM_HOST,
            litellm_key=LITELLM_KEY,
            record_stats=True,
            session_id=session_id,
        )
        original_model_name = route_res.get("original_model") or model_name
        model_name = route_res["selected_model"]
        body["model"] = model_name
        router_headers = route_res.get("headers") or {}
        router_banner = route_res.get("notify_banner") or ""
        router_banner_sent = False
        if route_res.get("langfuse_metadata"):
            meta_obj = body.get("metadata")
            if not isinstance(meta_obj, dict):
                meta_obj = {}
                body["metadata"] = meta_obj
            meta_obj["sarrera_router"] = route_res["langfuse_metadata"]

        tpol = (cfg.get("tier_policies") or {}).get(tier_id) or {}
        priority = int(tpol.get("priority", 10))
        policy = tpol.get("saturation_policy") or cfg.get("active_mode", "queue_notify")
        notify_client = bool(cfg.get("notify_client_on_queue", True) and tpol.get("notify_client", True))
        enable_overflow = bool(cfg.get("enable_overflow_fallback", True) or policy == "overflow_fallback")
        fallback_model = (tpol.get("fallback_model") or "").strip()
        timeout_sec = float(tpol.get("queue_timeout_sec") or cfg.get("queue_timeout_sec") or 60)

        req_id = f"req-{secrets.token_hex(4)}"
        enqueued_at = time.time()
        candidates = _find_candidate_hosts_for_model(model_name, inv_hosts)

        sse_headers_sent = False
        overflowed_from = None
        waited_ms = 0
        was_queued = False

        with QOS_COND:
            QOS_COUNTERS["total_requests"] += 1
            tier_counters = QOS_COUNTERS["by_tier"].setdefault(
                tier_id, {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0}
            )
            chosen_host = _pick_free_host_locked(candidates, cfg, tier_id)

            if chosen_host is None and enable_overflow and fallback_model and fallback_model != model_name:
                fb_candidates = _find_candidate_hosts_for_model(fallback_model, inv_hosts)
                fb_host = _pick_free_host_locked(fb_candidates, cfg, tier_id)
                if fb_host is not None:
                    chosen_host = fb_host
                    overflowed_from = model_name
                    model_name = fallback_model
                    body["model"] = fallback_model
                    QOS_COUNTERS["overflow_count"] += 1
                    tier_counters["overflowed"] += 1

            if chosen_host is None and policy == "fast_reject_429":
                QOS_COUNTERS["rejected_429_count"] += 1
                tier_counters["rejected"] += 1
                _record_qos_history_locked({
                    "id": req_id,
                    "tier": tier_id,
                    "model": model_name,
                    "node_name": "-",
                    "target_host": "-",
                    "user": user_label,
                    "status": "rejected_429",
                    "waited_ms": 0,
                    "duration_ms": 0,
                    "policy_applied": "fast_reject_429",
                    "overflow_used": False,
                    "client_notified": True,
                    "timestamp": int(time.time()),
                })
                self._send_json(
                    429,
                    {
                        "error": {
                            "message": (
                                f"[Sarrera QoS] Capacidad máxima concurrente alcanzada para '{model_name}' "
                                f"({tier_id}). Todos los nodos están ocupados y la política activa es rechazo rápido (429)."
                            ),
                            "type": "rate_limit_error",
                            "code": "sarrera_capacity_exceeded",
                        }
                    },
                    extra_headers={"Retry-After": "5", "X-Sarrera-QoS-Status": "rejected_429"},
                )
                return

            if chosen_host is None:
                max_q = int(cfg.get("max_global_queue_size", 40))
                if len(WAITING_QUEUE) >= max_q:
                    QOS_COUNTERS["rejected_429_count"] += 1
                    tier_counters["rejected"] += 1
                    self._send_json(
                        429,
                        {
                            "error": {
                                "message": "[Sarrera QoS] La cola de espera del clúster está llena. Inténtalo en unos segundos.",
                                "type": "rate_limit_error",
                                "code": "sarrera_queue_full",
                            }
                        },
                        extra_headers={"Retry-After": "10", "X-Sarrera-QoS-Status": "queue_full"},
                    )
                    return

                was_queued = True
                QOS_COUNTERS["queued_count"] += 1
                tier_counters["queued"] += 1
                if notify_client:
                    QOS_COUNTERS["notified_count"] += 1

                q_item = {
                    "id": req_id,
                    "tier": tier_id,
                    "priority": priority,
                    "model": model_name,
                    "user": user_label,
                    "enqueued_at": enqueued_at,
                    "policy": policy,
                    "notify_client": notify_client,
                    "is_simulated": False,
                }
                WAITING_QUEUE.append(q_item)
                _sort_waiting_queue_locked(cfg)
                q_pos = WAITING_QUEUE.index(q_item) + 1
                active_cnt = len(ACTIVE_REQUESTS)

                if is_stream and notify_client:
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                    self.send_header("Cache-Control", "no-cache")
                    self.send_header("X-Sarrera-QoS-Status", "queued")
                    self.send_header("X-Sarrera-QoS-Tier", tier_id)
                    for rhk, rhv in router_headers.items():
                        self.send_header(rhk, rhv)
                    self.end_headers()
                    sse_headers_sent = True
                    if router_banner and not router_banner_sent:
                        self._emit_sse_delta(req_id, model_name, router_banner)
                        router_banner_sent = True
                    self._emit_sse_delta(
                        req_id,
                        model_name,
                        (
                            f"> ⏳ **[Sarrera QoS]** Todos los nodos para `{model_name}` están ocupados "
                            f"({active_cnt} inferencias en curso). Estás en la **posición #{q_pos}** de la cola "
                            f"(Prioridad: **{tier_id.upper()}**). Esperando máquina libre...\n\n"
                        ),
                    )

                while True:
                    if q_item not in WAITING_QUEUE:
                        return
                    elapsed_wait = time.time() - enqueued_at
                    if elapsed_wait >= timeout_sec:
                        WAITING_QUEUE.remove(q_item)
                        QOS_COUNTERS["timeout_count"] += 1
                        if sse_headers_sent:
                            self._emit_sse_delta(
                                req_id,
                                model_name,
                                f"> ⚠️ **[Sarrera QoS]** Tiempo máximo de espera en cola agotado ({int(timeout_sec)}s).\n",
                            )
                            self.wfile.write(b"data: [DONE]\n\n")
                            self.wfile.flush()
                        else:
                            self._send_json(
                                504,
                                {
                                    "error": {
                                        "message": f"[Sarrera QoS] Tiempo de espera en cola agotado ({int(timeout_sec)}s).",
                                        "type": "timeout_error",
                                        "code": "sarrera_queue_timeout",
                                    }
                                },
                            )
                        return

                    cfg = load_qos_config()
                    _sort_waiting_queue_locked(cfg)
                    if WAITING_QUEUE and WAITING_QUEUE[0]["id"] == req_id:
                        chosen_host = _pick_free_host_locked(candidates, cfg, tier_id)
                        if chosen_host is not None:
                            WAITING_QUEUE.remove(q_item)
                            break
                    QOS_COND.wait(timeout=0.5)

                waited_ms = int((time.time() - enqueued_at) * 1000)
                QOS_COUNTERS["total_wait_ms"] += waited_ms
                _record_wait_sample_locked(tier_id, waited_ms)

            started_at = time.time()
            node_label = chosen_host.get("node_name", chosen_host.get("host", "worker"))
            chosen_ip = chosen_host.get("host", "")
            norm_m = model_name.replace("ollama/", "").replace("openai/", "").strip().lower()
            MODEL_LAST_USED[(chosen_ip, norm_m)] = started_at
            ACTIVE_REQUESTS[req_id] = {
                "id": req_id,
                "tier": tier_id,
                "model": model_name,
                "node_name": node_label,
                "target_host": chosen_host.get("host", ""),
                "user": user_label,
                "started_at": started_at,
                "overflowed_from": overflowed_from,
                "is_simulated": False,
            }

        # Forward to LiteLLM now that we hold an active slot
        try:
            if sse_headers_sent:
                self._emit_sse_delta(
                    req_id,
                    model_name,
                    f"> ✅ **[Sarrera QoS]** Nodo `{node_label}` asignado tras **{round(waited_ms / 1000.0, 1)}s** en cola:\n\n",
                )
            elif is_stream and overflowed_from and notify_client:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("X-Sarrera-QoS-Status", "overflow_fallback")
                for rhk, rhv in router_headers.items():
                    self.send_header(rhk, rhv)
                self.end_headers()
                sse_headers_sent = True
                if router_banner and not router_banner_sent:
                    self._emit_sse_delta(req_id, model_name, router_banner)
                    router_banner_sent = True
                self._emit_sse_delta(
                    req_id,
                    model_name,
                    (
                        f"> ⚡ **[Sarrera QoS]** Nodos de `{overflowed_from}` al 100%. "
                        f"Redirigiendo automáticamente a `{model_name}` en `{node_label}` sin espera:\n\n"
                    ),
                )

            upstream_url = f"{LITELLM_HOST.rstrip('/')}{path}"
            payload_bytes = json.dumps(body).encode("utf-8")
            up_req = urllib.request.Request(upstream_url, data=payload_bytes, method="POST")
            up_req.add_header("Content-Type", "application/json")
            if auth_header:
                up_req.add_header("Authorization", auth_header)
            else:
                up_req.add_header("Authorization", f"Bearer {LITELLM_KEY}")

            with urllib.request.urlopen(up_req, timeout=120) as up_resp:
                if is_stream:
                    if not sse_headers_sent:
                        self.send_response(up_resp.status)
                        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                        self.send_header("Cache-Control", "no-cache")
                        self.send_header("X-Sarrera-QoS-Node", node_label)
                        self.send_header("X-Sarrera-QoS-Tier", tier_id)
                        self.send_header("X-Sarrera-Guardrails-Action", gr["decision"])
                        self.send_header("X-Sarrera-Guardrails-Scope", gr["scope_type"])
                        for rhk, rhv in router_headers.items():
                            self.send_header(rhk, rhv)
                        self.end_headers()
                        sse_headers_sent = True
                    if router_banner and not router_banner_sent:
                        self._emit_sse_delta(req_id, model_name, router_banner)
                        router_banner_sent = True
                    if guardrails_redacted and gr.get("notify_on_redact"):
                        rules_str = ", ".join(gr.get("triggered_rule_names") or gr.get("triggered_rules") or [])
                        self._emit_sse_delta(
                            req_id,
                            model_name,
                            f"> 🛡️ **[Sarrera DLP]** Se anonimizaron automáticamente **{gr['redacted_count']}** dato(s) sensible(s) ({rules_str}) antes de enviar al modelo.\n\n",
                        )
                    for raw_line in up_resp:
                        self.wfile.write(raw_line)
                        self.wfile.flush()
                else:
                    resp_body = up_resp.read()
                    self.send_response(up_resp.status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(resp_body)))
                    self.send_header("X-Sarrera-QoS-Node", node_label)
                    self.send_header("X-Sarrera-QoS-Tier", tier_id)
                    self.send_header("X-Sarrera-QoS-Wait-Ms", str(waited_ms))
                    self.send_header("X-Sarrera-Guardrails-Action", gr["decision"])
                    self.send_header("X-Sarrera-Guardrails-Scope", gr["scope_type"])
                    if policy_actions:
                        self.send_header("X-Sarrera-Policy-Applied", ",".join(policy_actions))
                    if guardrails_redacted:
                        self.send_header("X-Sarrera-Guardrails-Redacted-Count", str(gr["redacted_count"]))
                    for rhk, rhv in router_headers.items():
                        self.send_header(rhk, rhv)
                    self.end_headers()
                    self.wfile.write(resp_body)
        except urllib.error.HTTPError as he:
            err_body = he.read()
            if not sse_headers_sent:
                self.send_response(he.code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(err_body)))
                self.end_headers()
                self.wfile.write(err_body)
        except Exception as e:
            if not sse_headers_sent:
                self._send_json(502, {"error": {"message": f"Upstream inference error: {e}"}})
        finally:
            with QOS_COND:
                removed = ACTIVE_REQUESTS.pop(req_id, None)
                if removed is not None:
                    QOS_COUNTERS["completed"] += 1
                    QOS_COUNTERS["by_tier"].setdefault(
                        tier_id, {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0}
                    )["completed"] += 1
                    _record_qos_history_locked({
                        "id": req_id,
                        "tier": tier_id,
                        "model": model_name,
                        "original_model": original_model_name,
                        "router_category": route_res.get("category", "none"),
                        "node_name": removed.get("node_name", ""),
                        "target_host": removed.get("target_host", ""),
                        "user": user_label,
                        "status": "completed",
                        "waited_ms": waited_ms,
                        "duration_ms": int((time.time() - started_at) * 1000),
                        "policy_applied": "overflow_fallback" if overflowed_from else (policy if was_queued else "direct"),
                        "overflow_used": bool(overflowed_from),
                        "client_notified": bool(was_queued and notify_client),
                        "timestamp": int(time.time()),
                    })
                QOS_COND.notify_all()

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/")
        query = parse_qs(parsed.query)

        if path == "/health" or path == "":
            self._send_json(200, {"status": "ok", "service": "sarrera-prometheus-discovery", "version": "1.16.1"})
            return

        if path.startswith("/v1/"):
            self._proxy_v1_get_to_litellm()
            return

        if path == "/guardrails/status":
            self._send_json(200, guardrails.get_guardrails_status_snapshot())
            return

        if path == "/guardrails/config":
            self._send_json(200, guardrails.load_guardrails_config())
            return

        if path == "/guardrails/catalog":
            self._send_json(200, {"rules": guardrails.RULE_CATALOG, "presets": list(guardrails.PRESET_PROFILES.values())})
            return

        if path == "/guardrails/presets":
            self._send_json(200, {"presets": list(guardrails.PRESET_PROFILES.values())})
            return

        if path == "/router/status":
            with QOS_COND:
                active_snap = list(ACTIVE_REQUESTS.values())
            snap = smart_router.get_router_status_snapshot(
                litellm_models=fetch_litellm_models(),
                inv_hosts=get_cached_hosts_inventory().get("hosts") or [],
                active_requests=active_snap,
                qos_config=load_qos_config(),
            )
            self._send_json(200, snap)
            return

        if path == "/router/config":
            self._send_json(200, smart_router.load_router_config())
            return

        if path == "/qos/status":
            self._send_json(200, get_qos_status_snapshot())
            return

        if path == "/qos/config":
            self._send_json(200, load_qos_config())
            return

        if path == "/ping":
            target_url = (query.get("url") or [""])[0].strip()
            eng = (query.get("engine") or [""])[0].strip()
            if not target_url:
                self._send_json(400, {"error": "Missing 'url' query parameter"})
                return
            result = probe_inference_node(target_url, engine=eng)
            self._send_json(200 if result.get("reachable") else 502, result)
            return

        if path == "/hosts":
            refresh_flag = (query.get("refresh") or [""])[0].strip()
            inv = get_hosts_inventory() if refresh_flag in ("1", "true", "yes") else get_cached_hosts_inventory()
            self._send_json(200, inv)
            return

        if path == "/targets/node-exporter":
            nodes = get_registered_nodes()
            targets = []
            for n in nodes:
                targets.append({
                    "targets": [f"{n['host']}:9100"],
                    "labels": {
                        "node_name": n["node_name"],
                        "instance": n["host"],
                        "role": "compute-node"
                    }
                })
            self._send_json(200, targets)
            return

        if path == "/targets/cadvisor":
            nodes = get_registered_nodes()
            targets = []
            for n in nodes:
                targets.append({
                    "targets": [f"{n['host']}:8080"],
                    "labels": {
                        "node_name": n["node_name"],
                        "instance": n["host"],
                        "role": "container-telemetry"
                    }
                })
            self._send_json(200, targets)
            return

        if path == "/targets/dcgm-exporter":
            nodes = get_registered_nodes()
            targets = []
            for n in nodes:
                if is_port_open(n["host"], 9400):
                    targets.append({
                        "targets": [f"{n['host']}:9400"],
                        "labels": {
                            "node_name": n["node_name"],
                            "instance": n["host"],
                            "role": "gpu-telemetry"
                        }
                    })
            self._send_json(200, targets)
            return

        if path == "/pools":
            inv = get_cached_hosts_inventory()
            self._send_json(200, pools_analytics.build_pools_with_hosts(inv))
            return

        if path == "/analytics/efficiency":
            q = parse_qs(parsed.query)
            idle_thr = int((q.get("idle_threshold_sec") or ["600"])[0] or 600)
            inv = get_cached_hosts_inventory()
            qos_snap = get_qos_status_snapshot()
            pools_cfg = pools_analytics.load_pools_config()
            with QOS_COND:
                wait_copy = {k: list(v) for k, v in QOS_WAIT_SAMPLES.items()}
            self._send_json(200, pools_analytics.compute_efficiency_snapshot(
                inventory=inv,
                qos_snapshot=qos_snap,
                pools_cfg=pools_cfg,
                model_last_used=dict(MODEL_LAST_USED),
                wait_samples_by_tier=wait_copy,
                idle_threshold_sec=max(30, idle_thr),
            ))
            return

        if path == "/analytics/quota-fairness":
            inv = get_cached_hosts_inventory()
            qos_snap = get_qos_status_snapshot()
            pools_cfg = pools_analytics.load_pools_config()
            self._send_json(200, pools_analytics.compute_quota_fairness_snapshot(
                qos_snapshot=qos_snap,
                pools_cfg=pools_cfg,
                inventory=inv,
            ))
            return

        if path == "/analytics/cluster-health":
            inv = get_cached_hosts_inventory()
            qos_snap = get_qos_status_snapshot()
            pools_cfg = pools_analytics.load_pools_config()
            with QOS_COND:
                wait_copy = {k: list(v) for k, v in QOS_WAIT_SAMPLES.items()}
            eff = pools_analytics.compute_efficiency_snapshot(
                inventory=inv,
                qos_snapshot=qos_snap,
                pools_cfg=pools_cfg,
                model_last_used=dict(MODEL_LAST_USED),
                wait_samples_by_tier=wait_copy,
            )
            self._send_json(200, pools_analytics.compute_cluster_health_summary(
                inventory=inv,
                qos_snapshot=qos_snap,
                pools_cfg=pools_cfg,
                efficiency_snapshot=eff,
            ))
            return

        if path == "/policies":
            self._send_json(200, governance_policies.list_policies())
            return

        if path == "/targets/all":
            nodes = get_registered_nodes()
            self._send_json(200, {
                "count": len(nodes),
                "nodes": nodes,
                "env_map": {
                    "os.environ/GPU_PREMIUM_HOST": os.environ.get("GPU_PREMIUM_HOST", ""),
                    "os.environ/GPU_ENTRY_HOST": os.environ.get("GPU_ENTRY_HOST", ""),
                    "os.environ/CPU_CLUSTER_HOST": os.environ.get("CPU_CLUSTER_HOST", ""),
                    "os.environ/MAGNITUDE_HOST": os.environ.get("MAGNITUDE_HOST", ""),
                }
            })
            return

        self._send_json(404, {
            "error": "Not found",
            "available_paths": [
                "/router/status",
                "/router/config",
                "/router/preset",
                "/router/test",
                "/router/clear",
                "/qos/status",
                "/qos/config",
                "/qos/simulate",
                "/qos/clear",
                "/hosts",
                "/hosts/pull",
                "/hosts/delete-model",
                "/targets/node-exporter",
                "/targets/cadvisor",
                "/targets/dcgm-exporter",
                "/targets/all",
                "/ping?url=<api_base>",
                "/health"
            ]
        })

    def do_POST(self):
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/")
        try:
            body = self._read_json_body()
        except Exception as e:
            self._send_json(400, {"error": f"Invalid JSON body: {e}"})
            return

        if path in ("/v1/chat/completions", "/v1/completions", "/qos/v1/chat/completions"):
            norm_path = "/v1/chat/completions" if "chat" in path else "/v1/completions"
            self._handle_v1_qos_inference(norm_path, body)
            return

        if path in ("/v1/embeddings", "/v1/responses"):
            self._handle_v1_guardrails_only_proxy(path, body)
            return

        if path == "/guardrails/config":
            updated = guardrails.save_guardrails_config(body)
            self._send_json(200, {"status": "updated", "config": updated, "snapshot": guardrails.get_guardrails_status_snapshot()})
            return

        if path == "/guardrails/policy/group":
            gid = str(body.get("group_id") or "").strip()
            pol = body.get("policy")
            if not gid or not isinstance(pol, dict):
                self._send_json(400, {"error": "Both 'group_id' and 'policy' object are required"})
                return
            updated = guardrails.upsert_scoped_policy("group", gid, pol)
            self._send_json(200, {"status": "updated", "group_id": gid, "config": updated, "snapshot": guardrails.get_guardrails_status_snapshot()})
            return

        if path == "/guardrails/policy/group/delete":
            gid = str(body.get("group_id") or "").strip()
            if not gid:
                self._send_json(400, {"error": "Missing 'group_id'"})
                return
            updated = guardrails.delete_scoped_policy("group", gid)
            self._send_json(200, {"status": "deleted", "group_id": gid, "config": updated, "snapshot": guardrails.get_guardrails_status_snapshot()})
            return

        if path == "/guardrails/policy/user":
            uid = str(body.get("user_id") or "").strip()
            pol = body.get("policy")
            if not uid or not isinstance(pol, dict):
                self._send_json(400, {"error": "Both 'user_id' and 'policy' object are required"})
                return
            updated = guardrails.upsert_scoped_policy("user", uid, pol)
            self._send_json(200, {"status": "updated", "user_id": uid, "config": updated, "snapshot": guardrails.get_guardrails_status_snapshot()})
            return

        if path == "/guardrails/policy/user/delete":
            uid = str(body.get("user_id") or "").strip()
            if not uid:
                self._send_json(400, {"error": "Missing 'user_id'"})
                return
            updated = guardrails.delete_scoped_policy("user", uid)
            self._send_json(200, {"status": "deleted", "user_id": uid, "config": updated, "snapshot": guardrails.get_guardrails_status_snapshot()})
            return

        if path == "/guardrails/test":
            prompt_text = str(body.get("prompt") or "")
            test_body = {
                "model": str(body.get("model") or "basic-coder"),
                "messages": [{"role": "user", "content": prompt_text}],
            }
            user_id = str(body.get("user_id") or "").strip()
            user_email = str(body.get("user_email") or "").strip()
            groups = body.get("groups") if isinstance(body.get("groups"), list) else []
            record_stats = bool(body.get("record_stats", False))
            res = guardrails.evaluate_inference_request(
                body=test_body,
                user_id=user_id,
                user_email=user_email,
                groups=[str(g) for g in groups if str(g).strip()],
                model=test_body["model"],
                source_ip=self._client_source_ip(),
                record_stats=record_stats,
                siem_callback=_forward_dlp_siem_event if record_stats else None,
            )
            redacted_prompt = prompt_text
            if res.get("modified_body") and isinstance(res["modified_body"].get("messages"), list):
                redacted_prompt = res["modified_body"]["messages"][0].get("content", prompt_text)
            res["redacted_prompt"] = redacted_prompt
            self._send_json(200, res)
            return

        if path == "/guardrails/clear":
            reset_counters = bool(body.get("reset_counters", False))
            snap = guardrails.clear_guardrails_history(reset_counters=reset_counters)
            self._send_json(200, {"status": "cleared", "snapshot": snap})
            return

        if path == "/guardrails/preset":
            preset_id = str(body.get("preset_id") or "").strip()
            scope_type = str(body.get("scope_type") or "global").strip()
            target_id = str(body.get("target_id") or "").strip()
            try:
                updated = guardrails.apply_preset_to_scope(preset_id, scope_type=scope_type, target_id=target_id)
                self._send_json(200, {"status": "preset_applied", "preset_id": preset_id, "config": updated, "snapshot": guardrails.get_guardrails_status_snapshot()})
            except Exception as e:
                self._send_json(400, {"error": str(e)})
            return

        if path == "/router/config":
            updated = smart_router.save_router_config(body)
            with QOS_COND:
                active_snap = list(ACTIVE_REQUESTS.values())
            snap = smart_router.get_router_status_snapshot(
                litellm_models=get_cached_litellm_models(),
                inv_hosts=get_cached_hosts_inventory().get("hosts") or [],
                active_requests=active_snap,
                qos_config=load_qos_config(),
            )
            self._send_json(200, {"status": "updated", "config": updated, "snapshot": snap})
            return

        if path == "/router/preset":
            preset_id = str(body.get("preset_id") or "").strip()
            try:
                updated = smart_router.apply_router_preset(preset_id)
                with QOS_COND:
                    active_snap = list(ACTIVE_REQUESTS.values())
                snap = smart_router.get_router_status_snapshot(
                    litellm_models=get_cached_litellm_models(),
                    inv_hosts=get_cached_hosts_inventory().get("hosts") or [],
                    active_requests=active_snap,
                    qos_config=load_qos_config(),
                )
                self._send_json(200, {"status": "preset_applied", "preset_id": preset_id, "config": updated, "snapshot": snap})
            except Exception as e:
                self._send_json(400, {"error": str(e)})
            return

        if path == "/router/test":
            prompt_text = str(body.get("prompt") or "")
            has_image = bool(body.get("has_image", False))
            has_tools = bool(body.get("has_tools", False))
            msg_content: object = prompt_text
            if has_image:
                msg_content = [
                    {"type": "text", "text": prompt_text},
                    {"type": "image_url", "image_url": {"url": "https://example.local/preview.png"}},
                ]
            test_body = {
                "model": str(body.get("model") or "sarrera-auto").strip(),
                "messages": [{"role": "user", "content": msg_content}],
            }
            if has_tools:
                test_body["tools"] = [{"type": "function", "function": {"name": "query_db", "parameters": {}}}]

            allowed_raw = body.get("allowed_models")
            allowed_list = [str(m).strip() for m in allowed_raw if str(m).strip()] if isinstance(allowed_raw, list) else []
            with QOS_COND:
                active_snap = list(ACTIVE_REQUESTS.values())
            force_llm = body.get("use_llm_classifier")
            if force_llm is not None:
                force_llm = bool(force_llm)
            res = smart_router.route_inference_request(
                body=test_body,
                requested_model=test_body["model"],
                tier_id=str(body.get("tier_id") or "tier-premium").strip(),
                user_id=str(body.get("user_id") or "simulator").strip(),
                user_email=str(body.get("user_email") or "").strip(),
                allowed_models=allowed_list,
                litellm_models=get_cached_litellm_models(),
                inv_hosts=get_cached_hosts_inventory().get("hosts") or [],
                active_requests=active_snap,
                qos_config=load_qos_config(),
                litellm_host=LITELLM_HOST,
                litellm_key=LITELLM_KEY,
                record_stats=bool(body.get("record_stats", False)),
                override_mode=body.get("override_mode"),
                override_strategy=body.get("override_strategy"),
                force_llm_classifier=force_llm,
                session_id=str(body.get("session_id") or "").strip(),
            )
            self._send_json(200, res)
            return

        if path == "/router/clear":
            reset_counters = bool(body.get("reset_counters", False))
            with QOS_COND:
                active_snap = list(ACTIVE_REQUESTS.values())
            smart_router.clear_router_history(reset_counters=reset_counters)
            snap = smart_router.get_router_status_snapshot(
                litellm_models=get_cached_litellm_models(),
                inv_hosts=get_cached_hosts_inventory().get("hosts") or [],
                active_requests=active_snap,
                qos_config=load_qos_config(),
            )
            self._send_json(200, {"status": "cleared", "snapshot": snap})
            return

        if path == "/qos/config":
            updated = save_qos_config(body)
            self._send_json(200, {"status": "updated", "config": updated})
            return

        if path == "/qos/simulate":
            # Launch a burst of concurrent requests across tiers to demonstrate live queueing & priority
            burst = body.get("requests")
            duration_sec = float(body.get("duration_sec", 12.0))
            if not isinstance(burst, list) or not burst:
                # Default realistic burst: first saturate with Basic & Standard, then inject Premium VIP requests
                burst = [
                    {"tier": "tier-basic", "model": "basic-coder", "user": "dev-junior-01", "delay": 0.0},
                    {"tier": "tier-basic", "model": "basic-coder", "user": "dev-junior-02", "delay": 0.05},
                    {"tier": "tier-standard", "model": "basic-coder", "user": "analyst-mid-01", "delay": 0.1},
                    {"tier": "tier-standard", "model": "basic-coder", "user": "analyst-mid-02", "delay": 0.15},
                    {"tier": "tier-basic", "model": "basic-coder", "user": "dev-junior-03", "delay": 0.2},
                    {"tier": "tier-basic", "model": "basic-coder", "user": "dev-junior-04", "delay": 0.25},
                    {"tier": "tier-premium", "model": "premium-coder", "user": "lead-arch-vip-01", "delay": 0.35},
                    {"tier": "tier-premium", "model": "premium-reasoning", "user": "staff-ai-vip-02", "delay": 0.4},
                ]

            def _spawn_burst(items, dur):
                for item in items:
                    d = float(item.get("delay", 0.0))
                    if d > 0:
                        time.sleep(d)
                    t_id = item.get("tier", "tier-basic")
                    m_name = item.get("model", "basic-coder")
                    u_lbl = item.get("user", "sim-client")
                    threading.Thread(
                        target=_run_simulated_request,
                        args=(t_id, m_name, u_lbl, dur),
                        daemon=True,
                    ).start()

            threading.Thread(target=_spawn_burst, args=(burst, duration_sec), daemon=True).start()
            time.sleep(0.5)
            self._send_json(200, {
                "status": "simulation_started",
                "spawned": len(burst),
                "duration_sec": duration_sec,
                "snapshot": get_qos_status_snapshot(),
            })
            return

        if path == "/qos/clear":
            with QOS_COND:
                ACTIVE_REQUESTS.clear()
                WAITING_QUEUE.clear()
                if body.get("reset_history", False):
                    QOS_HISTORY.clear()
                    QOS_COUNTERS["total_requests"] = 0
                    QOS_COUNTERS["completed"] = 0
                    QOS_COUNTERS["queued_count"] = 0
                    QOS_COUNTERS["notified_count"] = 0
                    QOS_COUNTERS["overflow_count"] = 0
                    QOS_COUNTERS["rejected_429_count"] = 0
                    QOS_COUNTERS["timeout_count"] = 0
                    QOS_COUNTERS["total_wait_ms"] = 0
                    for tk in QOS_COUNTERS["by_tier"]:
                        QOS_COUNTERS["by_tier"][tk] = {"completed": 0, "queued": 0, "overflowed": 0, "rejected": 0}
                QOS_COND.notify_all()
            self._send_json(200, {"status": "cleared", "snapshot": get_qos_status_snapshot()})
            return

        if path == "/hosts":
            node_name = (body.get("node_name") or "").strip()
            api_base = (body.get("api_base") or "").strip()
            role = (body.get("role") or "worker-node").strip()
            raw_engine = (body.get("engine") or "").strip().lower()
            if not api_base:
                self._send_json(400, {"error": "Missing 'api_base'"})
                return
            eng = detect_node_engine(api_base, raw_engine)
            normalized = normalize_api_base(api_base, engine=eng)
            host = extract_host(normalized)
            if not host:
                self._send_json(400, {"error": "Could not extract valid host/IP from 'api_base'"})
                return
            custom = load_custom_hosts()
            custom = [c for c in custom if c.get("host") != host]
            custom.append({
                "host": host,
                "node_name": node_name or host,
                "api_base": normalized,
                "role": role,
                "engine": eng,
            })
            save_custom_hosts(custom)
            probe = probe_inference_node(normalized, engine=eng)
            get_hosts_inventory()
            self._send_json(200, {"status": "registered", "host": host, "engine": eng, "probe": probe})
            return

        if path == "/hosts/delete":
            target_host = (body.get("host") or "").strip()
            custom = load_custom_hosts()
            custom = [c for c in custom if c.get("host") != target_host]
            save_custom_hosts(custom)
            get_hosts_inventory()
            self._send_json(200, {"status": "deleted", "host": target_host})
            return

        if path == "/pools":
            try:
                rec = pools_analytics.save_pool(body)
                self._send_json(200, {"pool": rec})
            except ValueError as e:
                self._send_json(400, {"error": str(e)})
            return

        if path == "/pools/delete":
            try:
                ok = pools_analytics.delete_pool(str(body.get("pool_id") or body.get("id") or ""))
                if not ok:
                    self._send_json(404, {"error": "Pool not found"})
                    return
                self._send_json(200, {"status": "deleted"})
            except ValueError as e:
                self._send_json(400, {"error": str(e)})
            return

        if path == "/models/size-estimate":
            inv = get_cached_hosts_inventory()
            pools_cfg = pools_analytics.load_pools_config()
            est = pools_analytics.estimate_model_vram(
                model_name=str(body.get("model_name") or body.get("model") or ""),
                params_b=body.get("params_b"),
                quantization=str(body.get("quantization") or "Q4_K_M"),
                context_length=int(body.get("context_length") or 8192),
                kv_cache_dtype=str(body.get("kv_cache_dtype") or "fp16"),
                inventory=inv,
                pools_cfg=pools_cfg,
            )
            self._send_json(200, est)
            return

        if path == "/policies":
            try:
                rec = governance_policies.upsert_policy(body, actor=str(body.get("actor") or "admin"))
                self._send_json(200, {"policy": rec})
            except ValueError as e:
                self._send_json(400, {"error": str(e)})
            return

        if path == "/policies/delete":
            try:
                ok = governance_policies.delete_policy(str(body.get("id") or ""))
                if not ok:
                    self._send_json(404, {"error": "Policy not found"})
                    return
                self._send_json(200, {"status": "deleted"})
            except ValueError as e:
                self._send_json(400, {"error": str(e)})
            return

        if path == "/policies/evaluate":
            raw_groups = body.get("group_ids") or body.get("groups") or []
            if isinstance(raw_groups, str):
                raw_groups = [g.strip() for g in raw_groups.split(",") if g.strip()]
            eff = governance_policies.evaluate_effective_policy(
                user_id=str(body.get("user_id") or ""),
                group_ids=raw_groups,
                tier_id=str(body.get("tier_id") or ""),
            )
            self._send_json(200, eff)
            return

        if path == "/hosts/pull":
            api_base = (body.get("api_base") or "").strip()
            model_name = (body.get("model") or "").strip()
            raw_engine = (body.get("engine") or "").strip().lower()
            if not api_base or not model_name:
                self._send_json(400, {"error": "Both 'api_base' and 'model' are required"})
                return
            eng = detect_node_engine(api_base, raw_engine)
            if eng == "magnitude":
                self._send_json(400, {
                    "error": (
                        "Magnitude manages GGUF/MoE pulls via its Web UI (:10100) or CLI: "
                        f"docker exec ai-magnitude-local magnitude pull {model_name}"
                    ),
                    "engine": "magnitude",
                })
                return
            normalized = normalize_api_base(api_base, engine=eng)
            host = extract_host(normalized)
            t = threading.Thread(
                target=_run_background_pull,
                args=(host, normalized, model_name),
                daemon=True,
            )
            t.start()
            # Wait briefly in case the model is already cached or fails immediately
            time.sleep(0.8)
            with PULLS_LOCK:
                state = ACTIVE_PULLS.get(f"{host}|{model_name}", {"status": "started"})
            self._send_json(200, {
                "status": "pull_initiated",
                "host": host,
                "model": model_name,
                "pull_state": state,
            })
            return

        if path == "/hosts/delete-model":
            api_base = (body.get("api_base") or "").strip()
            model_name = (body.get("model") or "").strip()
            raw_engine = (body.get("engine") or "").strip().lower()
            if not api_base or not model_name:
                self._send_json(400, {"error": "Both 'api_base' and 'model' are required"})
                return
            eng = detect_node_engine(api_base, raw_engine)
            if eng == "magnitude":
                self._send_json(400, {
                    "error": (
                        "Magnitude manages model removal via its Web UI (:10100) or CLI: "
                        f"docker exec ai-magnitude-local magnitude rm {model_name}"
                    ),
                    "engine": "magnitude",
                })
                return
            normalized = normalize_api_base(api_base, engine=eng)
            url = f"{resolve_ollama_action_url(normalized)}/api/delete"
            payload = json.dumps({"name": model_name}).encode("utf-8")
            req = urllib.request.Request(url, data=payload, method="DELETE")
            req.add_header("Content-Type", "application/json")
            try:
                with urllib.request.urlopen(req, timeout=15) as resp:
                    get_hosts_inventory()
                    self._send_json(200, {
                        "status": "deleted",
                        "model": model_name,
                        "http_status": resp.status,
                    })
            except Exception as e:
                self._send_json(502, {"error": f"Failed to delete model on {normalized}: {e}"})
            return

        self._send_json(404, {"error": "Unknown POST endpoint"})

    def log_message(self, format, *args):
        if "404" in str(args) or "500" in str(args):
            logging.warning("%s - %s", self.address_string(), format % args)


if __name__ == "__main__":
    server = ThreadingHTTPServer(("0.0.0.0", PORT), PrometheusDiscoveryHandler)
    logging.info(f"Sarrera Prometheus Dynamic Discovery & QoS Service running on port {PORT}")
    server.serve_forever()



