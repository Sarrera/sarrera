---
name: sarrera-audit-quota-fairness
description: >-
  Audit fair-share slot quotas across Sarrera Node Pools: compare Deserved vs
  Allocated vs Limit per tier, identify STARVED + BORROWING pairs, quantify
  reclaimable slots, and flag quota over-subscription. Read-only.
metadata:
  author: Sarrera Platform
  version: "1.16.0"
  tags:
    - sarrera
    - quota
    - fairness
    - qos
---

# Sarrera — Audit Quota Fairness

## Purpose
Answer one question: **is inference capacity shared fairly across tiers and Node Pools, and where can slots be reclaimed?**

**Read-only:** Report fairness imbalances and recommendations; never modify pool quotas.

## Tools (Sarrera MCP)
- `audit_quota_fairness` — primary source for `(pool, tier)` `deserved`, `allocated`, `limit`, `over_quota_used`, `deficit`, `pending_requests`, and `status`.
- `list_node_pools` — inspect `enable_over_quota_borrowing` and `over_quota_weight` settings.
- `get_qos_status` — verify live queued requests and waiting times.

## Workflow
1. Call `audit_quota_fairness`.
2. Lead immediately with any entry in `fairness_alerts` (especially `STARVED` + `BORROWING` pairs and `total_reclaimable_slots`).
3. Flag any pool with `over_subscribed: true` (`sum_deserved_slots > total_slots`).
4. Show the full `(pool_id, tier_id)` matrix and summarize the concrete recommendation (enable over-quota reclaim, rebalance `deserved_slots`, or add compute capacity).
