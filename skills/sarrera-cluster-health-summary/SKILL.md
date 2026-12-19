---
name: sarrera-cluster-health-summary
description: >-
  Point-in-time Sarrera cluster health check: returns a HEALTHY, DEGRADED, or STUCK
  verdict per Node Pool with the dominant blocker (offline nodes, pool saturated,
  scheduler stuck, quota oversubscribed, or high idle VRAM). Read-only.
metadata:
  author: Sarrera Platform
  version: "1.16.0"
  tags:
    - sarrera
    - cluster-health
    - node-pools
    - sre
---

# Sarrera — Cluster Health Summary

## Purpose
Answer one question: **is this Sarrera cluster healthy, and if not, what blocks each Node Pool right now?** Clearly separate a pool that is simply full (`pool_saturated`) from a stuck scheduler (`scheduler_stuck`) or unreachable compute nodes (`nodes_offline`).

**Read-only:** Never pull/delete models, change quotas, or mutate policies.

## Tools (Sarrera MCP)
- `get_cluster_health_summary` — primary verdict per Node Pool and cluster-wide.
- `list_hosts_inventory` — drill down into unreachable hosts, latency, and engine type (`ollama` / `magnitude`).
- `get_qos_status` — confirm current queue depth and oldest waiting request.

## Workflow
1. Call `get_cluster_health_summary`.
2. Report the overall `verdict` (`HEALTHY` | `DEGRADED` | `STUCK`) and `dominant_blocker`.
3. Present a table per Node Pool: `pool_id`, `verdict`, `reachable_nodes/total_nodes`, `free_slots/total_slots`, `idle_vram_gb`, `dominant_blocker`.
4. If `dominant_blocker` is `nodes_offline`, call `list_hosts_inventory` to name the offline hosts and engine errors.
5. Hand off: for unfair borrowing → `sarrera-audit-quota-fairness`; for idle VRAM waste → `sarrera-vram-utilization-overview`; for blocked requests → `sarrera-diagnose-failed-request`.
