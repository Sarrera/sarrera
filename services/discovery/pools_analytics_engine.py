"""
Sarrera Node Pools, Elastic Quotas, Efficiency Analytics & VRAM Sizing (v1.16.0)
================================================================================

Zero-dependency (Python stdlib) control-plane analytics engine inspired by
NVIDIA Run:ai Control Plane v2 dashboards, adapted for heterogeneous
Ollama/Magnitude/vLLM inference hosts without Kubernetes:

1. Node Pools with Deserved / Limit / Over-Quota Weight tier quotas.
2. Quota Fairness & Reclaim analyzer (STARVED vs BORROWING vs over-subscribed).
3. Real Efficiency, Idle Loaded VRAM & P50/P95/P99 Queue Wait-Time Analytics.
4. Per-Pool Cluster Health Verdict (HEALTHY / DEGRADED / STUCK).
5. Model VRAM Sizing & Host/Pool Compatibility Calculator.
"""

from __future__ import annotations

import json
import logging
import os
import re
import threading
import time
from typing import Any, Dict, List, Optional, Tuple

logger = logging.getLogger("sarrera.discovery.pools")

DEFAULT_POOLS_CONFIG_FILE = os.environ.get("POOLS_CONFIG_FILE", "/data/sarrera_pools_config.json")
_POOLS_LOCK = threading.RLock()

_TIER_ORDER = ("tier-premium", "tier-standard", "tier-basic")

DEFAULT_POOLS: List[Dict[str, Any]] = [
    {
        "pool_id": "pool-gpu-premium",
        "name": "GPU Premium Pool",
        "description": "High-VRAM accelerators (A100 / RTX 4090 / H100 / Magnitude Tiered)",
        "accelerator_type": "gpu",
        "vram_per_node_gb": 24.0,
        "hosts": [],
        "role_match": ["gpu-premium", "gpu-worker", "magnitude", "high-vram", "gpu-node"],
        "enable_over_quota_borrowing": True,
        "tier_quotas": {
            "tier-premium": {"deserved_slots": 1, "limit_slots": 4, "over_quota_weight": 3.0},
            "tier-standard": {"deserved_slots": 1, "limit_slots": 3, "over_quota_weight": 2.0},
            "tier-basic": {"deserved_slots": 0, "limit_slots": 2, "over_quota_weight": 1.0},
        },
    },
    {
        "pool_id": "pool-gpu-entry",
        "name": "GPU Entry Pool",
        "description": "Mid-range GPUs (RTX 3060 / 4060 / L4) for 7B-14B models",
        "accelerator_type": "gpu",
        "vram_per_node_gb": 12.0,
        "hosts": [],
        "role_match": ["gpu-entry", "entry"],
        "enable_over_quota_borrowing": True,
        "tier_quotas": {
            "tier-premium": {"deserved_slots": 1, "limit_slots": 3, "over_quota_weight": 2.0},
            "tier-standard": {"deserved_slots": 1, "limit_slots": 3, "over_quota_weight": 2.0},
            "tier-basic": {"deserved_slots": 0, "limit_slots": 2, "over_quota_weight": 1.0},
        },
    },
    {
        "pool_id": "pool-cpu",
        "name": "CPU Fallback Pool",
        "description": "CPU-only nodes for lightweight 1B-7B models and overflow workloads",
        "accelerator_type": "cpu",
        "vram_per_node_gb": 0.0,
        "hosts": [],
        "role_match": ["cpu-worker", "cpu", "cpu-cluster", "worker-node"],
        "enable_over_quota_borrowing": True,
        "tier_quotas": {
            "tier-premium": {"deserved_slots": 0, "limit_slots": 2, "over_quota_weight": 1.5},
            "tier-standard": {"deserved_slots": 1, "limit_slots": 2, "over_quota_weight": 1.5},
            "tier-basic": {"deserved_slots": 1, "limit_slots": 2, "over_quota_weight": 1.0},
        },
    },
]

_BYTES_PER_PARAM: Dict[str, float] = {
    "FP32": 4.0,
    "FP16": 2.0,
    "BF16": 2.0,
    "FP8": 1.05,
    "Q8_0": 1.05,
    "Q8": 1.05,
    "Q6_K": 0.82,
    "Q6": 0.82,
    "Q5_K_M": 0.70,
    "Q5_K_S": 0.67,
    "Q5_0": 0.68,
    "Q5": 0.70,
    "Q4_K_M": 0.58,
    "Q4_K_S": 0.54,
    "Q4_0": 0.55,
    "INT4": 0.55,
    "Q4": 0.58,
    "Q3_K_M": 0.45,
    "Q3": 0.45,
    "Q2_K": 0.35,
    "Q2": 0.35,
}


def _resolve_pools_path(path: Optional[str] = None) -> str:
    candidate = path or os.environ.get("POOLS_CONFIG_FILE", DEFAULT_POOLS_CONFIG_FILE)
    parent = os.path.dirname(os.path.abspath(candidate))
    try:
        os.makedirs(parent, exist_ok=True)
        if os.access(parent, os.W_OK):
            return candidate
    except OSError:
        pass
    return "/tmp/sarrera_pools_config.json"


def _deep_copy_default_pools() -> Dict[str, Any]:
    return {"pools": json.loads(json.dumps(DEFAULT_POOLS))}


def load_pools_config(config_path: Optional[str] = None) -> Dict[str, Any]:
    with _POOLS_LOCK:
        path = _resolve_pools_path(config_path)
        if not os.path.exists(path):
            return _deep_copy_default_pools()
        try:
            with open(path, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict) and isinstance(data.get("pools"), list):
                return data
        except Exception as exc:
            logger.warning("Failed to load pools config from %s: %s", path, exc)
        return _deep_copy_default_pools()


def _save_pools_config(cfg: Dict[str, Any], config_path: Optional[str] = None) -> None:
    path = _resolve_pools_path(config_path)
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}.{threading.get_ident()}"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp, path)


def save_pool(payload: Dict[str, Any], config_path: Optional[str] = None) -> Dict[str, Any]:
    pool_id = re.sub(r"[^a-zA-Z0-9_-]", "-", str(payload.get("pool_id") or "").strip().lower()).strip("-")
    if not pool_id:
        raise ValueError("pool_id is required")
    name = str(payload.get("name") or pool_id).strip()
    accel = str(payload.get("accelerator_type") or "gpu").strip().lower()
    if accel not in ("gpu", "cpu", "mixed"):
        accel = "gpu"
    try:
        vram_gb = max(0.0, float(payload.get("vram_per_node_gb") or 0.0))
    except (ValueError, TypeError):
        vram_gb = 0.0

    hosts_in = payload.get("hosts")
    hosts = [str(h).strip() for h in hosts_in if str(h).strip()] if isinstance(hosts_in, list) else []
    role_match_in = payload.get("role_match")
    role_match = [str(r).strip().lower() for r in role_match_in if str(r).strip()] if isinstance(role_match_in, list) else []

    raw_quotas = payload.get("tier_quotas") if isinstance(payload.get("tier_quotas"), dict) else {}
    tier_quotas: Dict[str, Dict[str, Any]] = {}
    for tid in _TIER_ORDER:
        q = raw_quotas.get(tid) if isinstance(raw_quotas.get(tid), dict) else {}
        deserved = max(0, int(q.get("deserved_slots", 1)))
        limit = max(deserved, int(q.get("limit_slots", max(deserved, 2))))
        try:
            weight = max(0.1, float(q.get("over_quota_weight", 1.0)))
        except (ValueError, TypeError):
            weight = 1.0
        tier_quotas[tid] = {
            "deserved_slots": deserved,
            "limit_slots": limit,
            "over_quota_weight": round(weight, 2),
        }
    for tid, q in raw_quotas.items():
        if tid not in tier_quotas and isinstance(q, dict):
            deserved = max(0, int(q.get("deserved_slots", 0)))
            limit = max(deserved, int(q.get("limit_slots", deserved)))
            tier_quotas[str(tid)] = {
                "deserved_slots": deserved,
                "limit_slots": limit,
                "over_quota_weight": round(max(0.1, float(q.get("over_quota_weight", 1.0))), 2),
            }

    record: Dict[str, Any] = {
        "pool_id": pool_id,
        "name": name,
        "description": str(payload.get("description") or "").strip(),
        "accelerator_type": accel,
        "vram_per_node_gb": round(vram_gb, 1),
        "hosts": hosts,
        "role_match": role_match,
        "enable_over_quota_borrowing": bool(payload.get("enable_over_quota_borrowing", True)),
        "tier_quotas": tier_quotas,
    }

    with _POOLS_LOCK:
        cfg = load_pools_config(config_path)
        pools = cfg.setdefault("pools", [])
        updated = False
        for i, existing in enumerate(pools):
            if existing.get("pool_id") == pool_id:
                pools[i] = record
                updated = True
                break
        if not updated:
            pools.append(record)
        _save_pools_config(cfg, config_path)
    return record


def delete_pool(pool_id: str, config_path: Optional[str] = None) -> bool:
    target = str(pool_id or "").strip().lower()
    if not target:
        raise ValueError("pool_id is required")
    with _POOLS_LOCK:
        cfg = load_pools_config(config_path)
        before = len(cfg.get("pools") or [])
        cfg["pools"] = [p for p in (cfg.get("pools") or []) if p.get("pool_id") != target]
        if len(cfg["pools"]) == before:
            return False
        _save_pools_config(cfg, config_path)
    return True


def resolve_host_pool(
    host_ip: str,
    host_role: str = "",
    pools_cfg: Optional[Dict[str, Any]] = None,
    reachable: Optional[bool] = None,
) -> Optional[Dict[str, Any]]:
    cfg = pools_cfg if isinstance(pools_cfg, dict) else load_pools_config()
    pools = cfg.get("pools") or []
    h_clean = str(host_ip or "").strip().lower()
    r_clean = str(host_role or "").strip().lower()

    # 1. Explicit host assignment always wins (even for control-plane hosts)
    for pool in pools:
        assigned = [str(x).strip().lower() for x in (pool.get("hosts") or [])]
        if h_clean and h_clean in assigned:
            return pool

    # 2. Control-plane hubs without Ollama are management nodes, not failed GPU workers
    if "control-plane" in r_clean and reachable is False:
        return None

    # 3. Role substring fallback
    for pool in pools:
        for token in (pool.get("role_match") or []):
            tok = str(token).strip().lower()
            if tok and (tok in r_clean or tok in h_clean):
                return pool

    # 4. Default to first pool (or synthetic)
    if pools:
        return pools[0]
    return {
        "pool_id": "pool-default",
        "name": "Default Pool",
        "accelerator_type": "mixed",
        "vram_per_node_gb": 0.0,
        "enable_over_quota_borrowing": True,
        "tier_quotas": {},
    }


def build_pools_with_hosts(
    inventory: Optional[Dict[str, Any]] = None,
    config_path: Optional[str] = None,
) -> Dict[str, Any]:
    """Returns configured pools enriched with live resolved_hosts, unassigned_hosts, and available_hosts."""
    cfg = load_pools_config(config_path)
    pools = [dict(p) for p in (cfg.get("pools") or [])]
    inv_hosts = (inventory or {}).get("hosts") or []
    resolved_by_pool: Dict[str, List[Dict[str, Any]]] = {p["pool_id"]: [] for p in pools}
    unassigned_hosts: List[Dict[str, Any]] = []
    available_hosts: List[Dict[str, Any]] = []

    for h in inv_hosts:
        hip = str(h.get("host") or "")
        role = str(h.get("role") or "worker-node")
        reachable = bool(h.get("reachable", False))
        pool = resolve_host_pool(hip, role, cfg, reachable=reachable)
        summary = {
            "host": hip,
            "node_name": str(h.get("node_name") or hip),
            "role": role,
            "engine": str(h.get("engine") or "ollama"),
            "reachable": reachable,
            "latency_ms": h.get("latency_ms"),
            "models_count": len(h.get("models") or []),
            "pool_id": pool["pool_id"] if pool else None,
            "explicit": bool(pool and hip.lower() in [str(x).strip().lower() for x in (pool.get("hosts") or [])]),
        }
        available_hosts.append(summary)
        if pool is None:
            unassigned_hosts.append(summary)
        else:
            resolved_by_pool.setdefault(pool["pool_id"], []).append(summary)

    for p in pools:
        p["resolved_hosts"] = resolved_by_pool.get(p["pool_id"], [])

    return {
        "pools": pools,
        "available_hosts": available_hosts,
        "unassigned_hosts": unassigned_hosts,
    }


def compute_percentiles(samples_ms: List[float]) -> Dict[str, Any]:
    clean = sorted(max(0.0, float(x)) for x in (samples_ms or []))
    n = len(clean)
    buckets = {"<1s": 0, "1-5s": 0, "5-15s": 0, "15-60s": 0, ">60s": 0}
    for v in clean:
        if v < 1000.0:
            buckets["<1s"] += 1
        elif v < 5000.0:
            buckets["1-5s"] += 1
        elif v < 15000.0:
            buckets["5-15s"] += 1
        elif v < 60000.0:
            buckets["15-60s"] += 1
        else:
            buckets[">60s"] += 1
    if n == 0:
        return {"count": 0, "avg_ms": 0, "p50_ms": 0, "p95_ms": 0, "p99_ms": 0, "buckets": buckets}

    def _pct(p: float) -> int:
        idx = int(round((p / 100.0) * (n - 1)))
        idx = max(0, min(n - 1, idx))
        return int(round(clean[idx]))

    return {
        "count": n,
        "avg_ms": int(round(sum(clean) / float(n))),
        "p50_ms": _pct(50.0),
        "p95_ms": _pct(95.0),
        "p99_ms": _pct(99.0),
        "buckets": buckets,
    }


def compute_quota_fairness_snapshot(
    qos_snapshot: Dict[str, Any],
    pools_cfg: Optional[Dict[str, Any]] = None,
    inventory: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    cfg = pools_cfg if isinstance(pools_cfg, dict) else load_pools_config()
    nodes = (qos_snapshot or {}).get("nodes") or []
    active_reqs = (qos_snapshot or {}).get("active_requests") or []
    queue = (qos_snapshot or {}).get("queue") or []
    pools = cfg.get("pools") or []

    # Map hosts to pools
    host_to_pool: Dict[str, str] = {}
    pool_nodes: Dict[str, List[Dict[str, Any]]] = {p["pool_id"]: [] for p in pools}
    for n in nodes:
        hip = n.get("host", "")
        pool = resolve_host_pool(hip, n.get("role", ""), cfg, reachable=bool(n.get("reachable", False)))
        if pool is None:
            continue
        pid = pool["pool_id"]
        host_to_pool[hip] = pid
        pool_nodes.setdefault(pid, []).append(n)

    # Global pending counts by tier (pending requests are not yet bound to a node pool)
    pending_by_tier: Dict[str, int] = {}
    for q in queue:
        tid = str(q.get("tier") or "tier-basic")
        pending_by_tier[tid] = pending_by_tier.get(tid, 0) + 1

    # Active counts per (pool_id, tier_id)
    active_by_pool_tier: Dict[Tuple[str, str], int] = {}
    for r in active_reqs:
        pid = host_to_pool.get(r.get("target_host", ""), pools[0]["pool_id"] if pools else "pool-default")
        tid = str(r.get("tier") or "tier-basic")
        active_by_pool_tier[(pid, tid)] = active_by_pool_tier.get((pid, tid), 0) + 1

    pool_reports: List[Dict[str, Any]] = []
    fairness_alerts: List[Dict[str, Any]] = []
    total_reclaimable = 0

    for p in pools:
        pid = p["pool_id"]
        p_nodes = pool_nodes.get(pid) or []
        reachable_nodes = sum(1 for n in p_nodes if n.get("reachable"))
        total_slots = sum(int(n.get("max_slots") or 0) for n in p_nodes if n.get("reachable"))
        active_slots = sum(int(n.get("active_slots") or 0) for n in p_nodes if n.get("reachable"))
        tier_quotas = p.get("tier_quotas") or {}

        sum_deserved = sum(int((q or {}).get("deserved_slots", 0)) for q in tier_quotas.values())
        over_subscribed = bool(total_slots > 0 and sum_deserved > total_slots)

        quota_cells: List[Dict[str, Any]] = []
        starved_cells: List[Dict[str, Any]] = []
        borrowing_cells: List[Dict[str, Any]] = []
        sum_starved_deficit = 0
        sum_borrowing_over = 0

        for tid in sorted(set(list(_TIER_ORDER) + list(tier_quotas.keys()))):
            q = tier_quotas.get(tid) or {"deserved_slots": 0, "limit_slots": 0, "over_quota_weight": 1.0}
            deserved = int(q.get("deserved_slots", 0))
            limit_s = int(q.get("limit_slots", deserved))
            weight = float(q.get("over_quota_weight", 1.0))
            allocated = active_by_pool_tier.get((pid, tid), 0)
            pending = pending_by_tier.get(tid, 0)
            over_used = max(0, allocated - deserved)
            deficit = max(0, deserved - allocated)

            if pending > 0 and allocated < deserved:
                status = "STARVED"
                sum_starved_deficit += deficit
            elif over_used > 0:
                status = "BORROWING"
                sum_borrowing_over += over_used
            elif allocated > 0:
                status = "BALANCED"
            else:
                status = "IDLE"

            cell = {
                "tier_id": tid,
                "deserved_slots": deserved,
                "allocated_slots": allocated,
                "limit_slots": limit_s,
                "over_quota_weight": round(weight, 2),
                "over_quota_used": over_used,
                "deficit": deficit,
                "pending_requests": pending,
                "status": status,
            }
            quota_cells.append(cell)
            if status == "STARVED":
                starved_cells.append(cell)
            elif status == "BORROWING":
                borrowing_cells.append(cell)

        reclaimable = min(sum_starved_deficit, sum_borrowing_over)
        total_reclaimable += reclaimable

        if starved_cells and borrowing_cells:
            fairness_alerts.append({
                "pool_id": pid,
                "pool_name": p.get("name", pid),
                "starved_tiers": [c["tier_id"] for c in starved_cells],
                "borrowing_tiers": [c["tier_id"] for c in borrowing_cells],
                "reclaimable_slots": reclaimable,
                "cause": "over_quota_borrowing",
                "recommendation": (
                    f"Reclaim up to {reclaimable} slot(s) from {', '.join(c['tier_id'] for c in borrowing_cells)} "
                    f"to satisfy starved tier(s) {', '.join(c['tier_id'] for c in starved_cells)}."
                ),
            })
        elif over_subscribed:
            fairness_alerts.append({
                "pool_id": pid,
                "pool_name": p.get("name", pid),
                "starved_tiers": [c["tier_id"] for c in starved_cells],
                "borrowing_tiers": [],
                "reclaimable_slots": 0,
                "cause": "quota_over_subscribed",
                "recommendation": (
                    f"Total deserved ({sum_deserved}) exceeds reachable pool capacity ({total_slots}). "
                    "Add compute nodes or lower deserved quotas."
                ),
            })

        pool_reports.append({
            "pool_id": pid,
            "name": p.get("name", pid),
            "description": p.get("description", ""),
            "accelerator_type": p.get("accelerator_type", "gpu"),
            "vram_per_node_gb": float(p.get("vram_per_node_gb") or 0.0),
            "enable_over_quota_borrowing": bool(p.get("enable_over_quota_borrowing", True)),
            "node_count": len(p_nodes),
            "reachable_nodes": reachable_nodes,
            "total_slots": total_slots,
            "active_slots": active_slots,
            "free_slots": max(0, total_slots - active_slots),
            "sum_deserved_slots": sum_deserved,
            "over_subscribed": over_subscribed,
            "reclaimable_slots": reclaimable,
            "quotas": quota_cells,
        })

    return {
        "timestamp": int(time.time()),
        "total_reclaimable_slots": total_reclaimable,
        "fairness_alerts": fairness_alerts,
        "pools": pool_reports,
    }


def compute_efficiency_snapshot(
    inventory: Dict[str, Any],
    qos_snapshot: Dict[str, Any],
    pools_cfg: Optional[Dict[str, Any]] = None,
    model_last_used: Optional[Dict[Tuple[str, str], float]] = None,
    wait_samples_by_tier: Optional[Dict[str, List[float]]] = None,
    idle_threshold_sec: int = 600,
    now: Optional[float] = None,
) -> Dict[str, Any]:
    ts = float(now if now is not None else time.time())
    cfg = pools_cfg if isinstance(pools_cfg, dict) else load_pools_config()
    hosts = (inventory or {}).get("hosts") or []
    active_reqs = (qos_snapshot or {}).get("active_requests") or []
    tiers_info = (qos_snapshot or {}).get("tiers") or []
    last_used_map = model_last_used or {}
    wait_map = wait_samples_by_tier or {}

    active_host_models = set()
    for r in active_reqs:
        m_clean = str(r.get("model") or "").replace("ollama/", "").replace("openai/", "").strip().lower()
        active_host_models.add((str(r.get("target_host") or ""), m_clean))

    total_loaded_vram_gb = 0.0
    idle_vram_gb = 0.0
    loaded_models: List[Dict[str, Any]] = []
    idle_models: List[Dict[str, Any]] = []

    for h in hosts:
        if not h.get("reachable"):
            continue
        hip = str(h.get("host") or "")
        hname = str(h.get("node_name") or hip)
        pool = resolve_host_pool(hip, h.get("role", ""), cfg, reachable=True)
        pid = pool["pool_id"] if pool else "unassigned"
        for rm in h.get("running_models") or []:
            if isinstance(rm, str):
                m_name = rm
                size_bytes = 0
            elif isinstance(rm, dict):
                m_name = str(rm.get("name") or rm.get("model") or "")
                size_bytes = int(rm.get("size_vram") or rm.get("size") or 0)
            else:
                continue
            if not m_name:
                continue
            vram_gb = round(size_bytes / float(1024 ** 3), 2) if size_bytes > 0 else 0.0
            m_key = m_name.replace("ollama/", "").replace("openai/", "").strip().lower()
            is_active_now = (hip, m_key) in active_host_models
            last_hit = float(last_used_map.get((hip, m_key), last_used_map.get(("", m_key), ts - idle_threshold_sec - 1 if not is_active_now else ts)))
            idle_sec = 0 if is_active_now else max(0, int(ts - last_hit))
            is_idle = (not is_active_now) and (idle_sec >= idle_threshold_sec)

            total_loaded_vram_gb += vram_gb
            entry = {
                "host": hip,
                "node_name": hname,
                "pool_id": pid,
                "model": m_name,
                "vram_gb": vram_gb,
                "active_now": is_active_now,
                "idle_seconds": idle_sec,
                "status": "ACTIVE" if is_active_now else ("IDLE" if is_idle else "WARM"),
            }
            loaded_models.append(entry)
            if is_idle:
                idle_vram_gb += vram_gb
                idle_entry = dict(entry)
                idle_entry["recommendation"] = (
                    f"Model '{m_name}' occupies {vram_gb:.1f} GB VRAM idle for {idle_sec}s on {hname}. "
                    "Consider unloading or shortening keep_alive."
                )
                idle_models.append(idle_entry)

    vram_waste_pct = (
        round((idle_vram_gb / total_loaded_vram_gb) * 100.0, 1)
        if total_loaded_vram_gb > 0
        else 0.0
    )

    # Queue wait-time distributions (global + per tier)
    all_samples: List[float] = []
    by_tier_dist: Dict[str, Dict[str, Any]] = {}
    for tid in _TIER_ORDER:
        samples = list(wait_map.get(tid) or [])
        all_samples.extend(samples)
        by_tier_dist[tid] = compute_percentiles(samples)
    for tid, samples in wait_map.items():
        if tid not in by_tier_dist:
            all_samples.extend(samples)
            by_tier_dist[tid] = compute_percentiles(samples)

    # Org-unit (tier) efficiency ranking
    ranking: List[Dict[str, Any]] = []
    for t in tiers_info:
        tid = str(t.get("tier_id") or "")
        act = int(t.get("active_requests") or 0)
        max_c = max(1, int(t.get("max_concurrent") or 1))
        util_avg = round(float(t.get("utilization_percent") or 0.0), 1)
        # Estimate p95 utilization factoring queue pressure
        q_cnt = int(t.get("queued_requests") or 0)
        util_p95 = round(min(100.0, util_avg + (15.0 if q_cnt > 0 else 0.0)), 1)
        if util_avg >= 60.0:
            cls = "WELL_UTILIZED"
        elif util_avg >= 15.0:
            cls = "UNDER_UTILIZED"
        else:
            cls = "IDLE"
        ranking.append({
            "tier_id": tid,
            "label": t.get("label", tid),
            "active_requests": act,
            "max_concurrent": max_c,
            "utilization_avg_pct": util_avg,
            "utilization_p95_pct": util_p95,
            "idle_slots_estimate": max(0, max_c - act),
            "classification": cls,
        })
    ranking.sort(key=lambda r: r["utilization_avg_pct"], reverse=True)

    return {
        "timestamp": int(ts),
        "idle_threshold_sec": idle_threshold_sec,
        "total_loaded_vram_gb": round(total_loaded_vram_gb, 2),
        "idle_vram_gb": round(idle_vram_gb, 2),
        "vram_waste_percent": vram_waste_pct,
        "loaded_models_count": len(loaded_models),
        "idle_models_count": len(idle_models),
        "loaded_models": loaded_models,
        "idle_models": idle_models,
        "wait_time_distribution": {
            "global": compute_percentiles(all_samples),
            "by_tier": by_tier_dist,
        },
        "org_unit_efficiency_ranking": ranking,
    }


def compute_cluster_health_summary(
    inventory: Dict[str, Any],
    qos_snapshot: Dict[str, Any],
    pools_cfg: Optional[Dict[str, Any]] = None,
    efficiency_snapshot: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    cfg = pools_cfg if isinstance(pools_cfg, dict) else load_pools_config()
    nodes = (qos_snapshot or {}).get("nodes") or []
    queue = (qos_snapshot or {}).get("queue") or []
    fairness = compute_quota_fairness_snapshot(qos_snapshot, cfg, inventory)
    eff = efficiency_snapshot or {}
    idle_by_pool: Dict[str, float] = {}
    for im in eff.get("idle_models") or []:
        pid = str(im.get("pool_id") or "")
        idle_by_pool[pid] = idle_by_pool.get(pid, 0.0) + float(im.get("vram_gb") or 0.0)

    oldest_wait = max((float(q.get("wait_seconds") or 0.0) for q in queue), default=0.0)
    pool_summaries: List[Dict[str, Any]] = []
    worst_rank = 0  # 0=HEALTHY, 1=DEGRADED, 2=STUCK

    for p_rep in fairness.get("pools") or []:
        pid = p_rep["pool_id"]
        p_nodes = [
            n for n in nodes
            if (lambda rp: rp is not None and rp["pool_id"] == pid)(
                resolve_host_pool(n.get("host", ""), n.get("role", ""), cfg, reachable=bool(n.get("reachable", False)))
            )
        ]
        offline_nodes = [n.get("node_name", n.get("host", "")) for n in p_nodes if not n.get("reachable")]
        free_slots = int(p_rep.get("free_slots") or 0)
        total_slots = int(p_rep.get("total_slots") or 0)
        pending_count = len(queue)
        over_sub = bool(p_rep.get("over_subscribed"))
        idle_gb = round(idle_by_pool.get(pid, 0.0), 2)

        if p_nodes and len(offline_nodes) == len(p_nodes):
            verdict = "STUCK"
            blocker = "nodes_offline"
            detail = f"All {len(p_nodes)} node(s) in {pid} are unreachable."
        elif pending_count > 0 and free_slots > 0 and oldest_wait >= 30.0:
            verdict = "STUCK"
            blocker = "scheduler_stuck"
            detail = f"{pending_count} request(s) waiting >={int(oldest_wait)}s while {free_slots} slot(s) are free."
        elif offline_nodes:
            verdict = "DEGRADED"
            blocker = "nodes_offline"
            detail = f"{len(offline_nodes)} node(s) offline: {', '.join(offline_nodes)}."
        elif total_slots > 0 and free_slots == 0:
            verdict = "DEGRADED"
            blocker = "pool_saturated"
            detail = f"Pool is full ({total_slots}/{total_slots} slots active). Not stuck — capacity bound."
        elif over_sub:
            verdict = "DEGRADED"
            blocker = "quota_oversubscribed"
            detail = f"Sum of deserved quotas ({p_rep['sum_deserved_slots']}) exceeds capacity ({total_slots})."
        elif idle_gb >= 12.0:
            verdict = "DEGRADED"
            blocker = "high_idle_vram"
            detail = f"{idle_gb:.1f} GB VRAM held by idle models."
        else:
            verdict = "HEALTHY"
            blocker = "none"
            detail = f"{p_rep['reachable_nodes']}/{p_rep['node_count']} nodes online, {free_slots} free slots."

        rank = {"HEALTHY": 0, "DEGRADED": 1, "STUCK": 2}[verdict]
        if rank > worst_rank:
            worst_rank = rank

        pool_summaries.append({
            "pool_id": pid,
            "name": p_rep.get("name", pid),
            "verdict": verdict,
            "dominant_blocker": blocker,
            "detail": detail,
            "reachable_nodes": p_rep["reachable_nodes"],
            "total_nodes": p_rep["node_count"],
            "free_slots": free_slots,
            "total_slots": total_slots,
            "idle_vram_gb": idle_gb,
        })

    overall_verdict = {0: "HEALTHY", 1: "DEGRADED", 2: "STUCK"}[worst_rank]
    dominant_pool = next((p for p in pool_summaries if p["verdict"] == overall_verdict and p["dominant_blocker"] != "none"), None)
    return {
        "timestamp": int(time.time()),
        "verdict": overall_verdict,
        "dominant_blocker": dominant_pool["dominant_blocker"] if dominant_pool else "none",
        "summary": dominant_pool["detail"] if dominant_pool else "All node pools operating within healthy thresholds.",
        "total_queued": len(queue),
        "oldest_wait_seconds": round(oldest_wait, 1),
        "pools": pool_summaries,
    }


def _parse_model_params_and_quant(model_name: str) -> Tuple[Optional[float], Optional[str]]:
    raw = str(model_name or "").strip().lower()
    if not raw:
        return None, None

    # MoE notation e.g. 8x7b, 8x22b
    params_b: Optional[float] = None
    moe_match = re.search(r"(\d+)\s*x\s*(\d+(?:\.\d+)?)\s*b\b", raw)
    if moe_match:
        experts = float(moe_match.group(1))
        size = float(moe_match.group(2))
        # Rough total unique parameter factor (~0.84 for shared attention/embed)
        params_b = round(experts * size * 0.84, 1)
    else:
        b_match = re.search(r"[:\-_/](\d+(?:\.\d+)?)\s*b\b", raw) or re.search(r"\b(\d+(?:\.\d+)?)\s*b\b", raw)
        if b_match:
            params_b = float(b_match.group(1))

    quant: Optional[str] = None
    q_match = re.search(r"(q[2-8]_k_[ms]|q[2-8]_0|q[2-8]|fp32|fp16|bf16|fp8|int4)", raw)
    if q_match:
        quant = q_match.group(1).upper()

    return params_b, quant


def estimate_model_vram(
    model_name: str = "",
    params_b: Optional[float] = None,
    quantization: str = "Q4_K_M",
    context_length: int = 8192,
    kv_cache_dtype: str = "fp16",
    inventory: Optional[Dict[str, Any]] = None,
    pools_cfg: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    parsed_params, parsed_quant = _parse_model_params_and_quant(model_name)
    effective_params = float(params_b) if (params_b is not None and float(params_b) > 0) else (parsed_params or 8.0)
    effective_quant = str(quantization or parsed_quant or "Q4_K_M").strip().upper()
    if parsed_quant and (not quantization or quantization.upper() == "AUTO"):
        effective_quant = parsed_quant

    bpp = _BYTES_PER_PARAM.get(effective_quant, _BYTES_PER_PARAM["Q4_K_M"])
    ctx = max(512, min(1048576, int(context_length or 8192)))
    kv_bytes_factor = 1.0 if str(kv_cache_dtype or "fp16").lower() in ("fp8", "q8_0") else (0.55 if "4" in str(kv_cache_dtype) else 2.0)

    weights_gb = effective_params * bpp
    # Heuristic KV cache estimate scaling smoothly across 7B->70B models
    kv_gb = (ctx / 8192.0) * (effective_params ** 0.85) * 0.14 * (kv_bytes_factor / 2.0)
    overhead_gb = 0.8 + (0.04 * effective_params)
    total_vram_gb = round(weights_gb + kv_gb + overhead_gb, 2)

    cfg = pools_cfg if isinstance(pools_cfg, dict) else load_pools_config()
    hosts = (inventory or {}).get("hosts") or []
    compatibility: List[Dict[str, Any]] = []
    recommended_pool = ""
    recommended_host = ""

    for h in hosts:
        hip = str(h.get("host") or "")
        hname = str(h.get("node_name") or hip)
        pool = resolve_host_pool(hip, h.get("role", ""), cfg, reachable=bool(h.get("reachable", False)))
        if pool is None:
            continue
        cap_gb = float(h.get("vram_total_gb") or pool.get("vram_per_node_gb") or 0.0)
        headroom = round(cap_gb - total_vram_gb, 2)
        if cap_gb <= 0:
            verdict = "CPU_ONLY"
        elif total_vram_gb <= cap_gb * 0.92:
            verdict = "FITS_PURE_VRAM"
            if not recommended_host:
                recommended_host = hname
                recommended_pool = pool["pool_id"]
        elif total_vram_gb <= cap_gb * 1.45:
            verdict = "PARTIAL_CPU_OFFLOAD"
        else:
            verdict = "INSUFFICIENT_VRAM"
        compatibility.append({
            "host": hip,
            "node_name": hname,
            "pool_id": pool["pool_id"],
            "pool_name": pool.get("name", pool["pool_id"]),
            "available_vram_gb": round(cap_gb, 1),
            "headroom_gb": headroom,
            "reachable": bool(h.get("reachable", False)),
            "verdict": verdict,
        })

    # Pool-level compatibility summary
    pool_compat: List[Dict[str, Any]] = []
    for p in cfg.get("pools") or []:
        cap_gb = float(p.get("vram_per_node_gb") or 0.0)
        if cap_gb <= 0:
            verdict = "CPU_ONLY"
        elif total_vram_gb <= cap_gb * 0.92:
            verdict = "FITS_PURE_VRAM"
            if not recommended_pool:
                recommended_pool = p["pool_id"]
        elif total_vram_gb <= cap_gb * 1.45:
            verdict = "PARTIAL_CPU_OFFLOAD"
        else:
            verdict = "INSUFFICIENT_VRAM"
        pool_compat.append({
            "pool_id": p["pool_id"],
            "name": p.get("name", p["pool_id"]),
            "vram_per_node_gb": round(cap_gb, 1),
            "headroom_gb": round(cap_gb - total_vram_gb, 2),
            "verdict": verdict,
        })

    return {
        "model_name": model_name,
        "params_b": round(effective_params, 2),
        "quantization": effective_quant,
        "context_length": ctx,
        "kv_cache_dtype": str(kv_cache_dtype or "fp16").lower(),
        "breakdown_gb": {
            "weights_gb": round(weights_gb, 2),
            "kv_cache_gb": round(kv_gb, 2),
            "overhead_gb": round(overhead_gb, 2),
            "total_vram_gb": total_vram_gb,
        },
        "recommended_pool": recommended_pool,
        "recommended_host": recommended_host,
        "pool_compatibility": pool_compat,
        "host_compatibility": compatibility,
    }
