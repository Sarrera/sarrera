---
name: sarrera-vram-utilization-overview
description: >-
  Detect wasted VRAM from idle Ollama/Magnitude models loaded without active traffic,
  inspect P50/P95/P99 queue wait times, and rank tiers/groups by real efficiency
  (WELL_UTILIZED, UNDER_UTILIZED, IDLE). Read-only.
metadata:
  author: Sarrera Platform
  version: "1.16.0"
  tags:
    - sarrera
    - vram
    - efficiency
    - observability
---

# Sarrera — VRAM Utilization & Efficiency Overview

## Purpose
Answer one question: **are held VRAM and allocated inference slots actually computing, or sitting idle?**

**Read-only:** Report idle models and waste metrics without unloading models or mutating hosts.

## Tools (Sarrera MCP)
- `get_vram_utilization_overview` — returns `idle_models`, `idle_vram_gb`, `vram_waste_percent`, `wait_time_distribution` (P50/P95/P99 + buckets), and `org_unit_efficiency_ranking`.
- `list_hosts_inventory` — cross-check installed vs loaded models per node.

## Workflow
1. Call `get_vram_utilization_overview` (default `idle_threshold_sec: 600`; adjust if requested).
2. Summarize `idle_vram_gb` / `total_loaded_vram_gb` (`vram_waste_percent%`).
3. List every idle model with `node_name`, `pool_id`, `model`, `vram_gb`, `idle_seconds`, and `recommendation`.
4. Show `wait_time_distribution.global` and per-tier P50/P95/P99 wait latency.
5. Present `org_unit_efficiency_ranking` grouped by `WELL_UTILIZED`, `UNDER_UTILIZED`, and `IDLE`.
