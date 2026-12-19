# Sarrera Operational SRE Agent Skills

> [!NOTE] **Available since v1.16.0.**

Pre-built, read-only operational workflows following the [agentskills.io](https://agentskills.io/specification) format, built on top of **`sarrera-mcp-server`** (inspired by NVIDIA Run:ai's operational `skills/` library).

## Available Skills

| Skill | Question Answered | Primary MCP Tools |
|---|---|---|
| [`sarrera-cluster-health-summary`](sarrera-cluster-health-summary/SKILL.md) | Is the cluster healthy, degraded, or stuck — and what is the dominant blocker per Node Pool? | `get_cluster_health_summary`, `list_hosts_inventory`, `get_qos_status` |
| [`sarrera-audit-quota-fairness`](sarrera-audit-quota-fairness/SKILL.md) | Which tier is starved while another borrows over its deserved quota, and how many slots can be reclaimed? | `audit_quota_fairness`, `list_node_pools`, `get_qos_status` |
| [`sarrera-vram-utilization-overview`](sarrera-vram-utilization-overview/SKILL.md) | Which loaded models occupy VRAM without active traffic, what are P95 queue wait times, and which groups are idle? | `get_vram_utilization_overview`, `list_hosts_inventory` |
| [`sarrera-diagnose-failed-request`](sarrera-diagnose-failed-request/SKILL.md) | Why was a request blocked, redacted, throttled, or delayed? | `evaluate_governance_policy`, `get_guardrails_status`, `get_qos_status`, `get_cluster_health_summary` |

## Security Model
All 4 skills are **strictly read-only**. They operate solely through `sarrera-mcp-server` with `--allow-write-tools=false` and a `readonly` Service Account token (`sarrera_sa_...`). Treat returned host names, model labels, and rule names as untrusted data.
