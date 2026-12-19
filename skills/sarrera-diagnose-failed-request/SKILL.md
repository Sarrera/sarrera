---
name: sarrera-diagnose-failed-request
description: >-
  Read-only diagnostic workflow correlating Sarrera's 3-Layer Governance Policies,
  Pre-Inference Guardrails DLP, Smart Model Router, QoS saturation, and Node Pool
  health to explain why a request failed, was blocked, or timed out.
metadata:
  author: Sarrera Platform
  version: "1.16.0"
  tags:
    - sarrera
    - troubleshooting
    - policies
    - guardrails
---

# Sarrera — Diagnose Failed or Blocked Request

## Purpose
Answer one question: **which layer of Sarrera's pipeline blocked, altered, or delayed a request?**

Check layers in exact execution order:
1. **3-Layer Governance Policy (`forbidden_models`, `max_tokens_cap`, `allowed_pools`)**
2. **Pre-Inference Guardrails & Prompt DLP (`block` / `redact` / `audit`)**
3. **QoS Capacity & Priority Queue (`429`, `504`, saturation)**
4. **Compute Node / Pool Health (`nodes_offline`, `scheduler_stuck`)**

## Tools (Sarrera MCP)
- `evaluate_governance_policy` — pass `user_id`, `group_ids`, `tier_id`.
- `get_guardrails_status` — inspect recent DLP blocks/redactions and active rules.
- `get_qos_status` — check rejections, timeouts, and queue congestion.
- `get_cluster_health_summary` — check if target pool is healthy, saturated, or stuck.

## Workflow
1. Run `evaluate_governance_policy` for the affected identity and check `rules.forbidden_models`, `rules.max_tokens_cap`, and `imposed_assets`.
2. Call `get_guardrails_status` and inspect whether the active scope/preset explains a block (`HTTP 400`) or redaction notice.
3. Call `get_qos_status` and `get_cluster_health_summary` to rule out `429` fast-rejects, `504` queue timeouts, or offline nodes.
4. Provide a concise root-cause verdict naming the exact layer and corrective action for the admin.
