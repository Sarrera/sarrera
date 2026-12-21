# Sarrera MCP Server & Operational SRE Agent Skills

> [!NOTE] **Available since v1.16.0.**

**`sarrera-mcp-server`** (`services/mcp/server.py`) is a zero-dependency [Model Context Protocol](https://modelcontextprotocol.io) server that lets AI assistants (Claude Code, Cursor, Antigravity, or Sarrera's own agents) inspect and diagnose a Sarrera cluster safely.

## 1. Security Model
- **Read-only by default**: `--allow-write-tools=false` (`SARRERA_ALLOW_WRITE_TOOLS=false`). Only the 12 read-only tools are listed or callable unless write mode is explicitly enabled.
- **Env-only secrets (`stdio`)**: `SARRERA_API_TOKEN` is never accepted as a CLI flag.
- **Edge protection (`http`)**: Caddy routes `/admin/mcp*` through `forward_auth auth:8002 /auth/verify`, validating either a browser session cookie or a `Bearer sarrera_sa_...` Service Account token.
- **Non-root container**: Runs as `USER sarrera` (`ai-mcp:8004`).

## 2. Client Configuration (`stdio`)

```json
{
  "mcpServers": {
    "sarrera": {
      "command": "python3",
      "args": ["/path/to/sarrera/services/mcp/server.py", "--transport", "stdio"],
      "env": {
        "SARRERA_BASE_URL": "https://sarrera.local",
        "SARRERA_API_TOKEN": "<your-readonly-service-account-token>"
      }
    }
  }
}
```

## 3. Tool Catalog

### Read-Only Tools (Always Exposed — 12)
- `get_cluster_health_summary`
- `audit_quota_fairness`
- `get_vram_utilization_overview`
- `list_node_pools`
- `list_hosts_inventory`
- `estimate_model_vram`
- `evaluate_governance_policy`
- `get_qos_status`
- `get_guardrails_status`
- `get_compliance_posture`
- `list_reports`
- `list_service_accounts`

### Opt-In Write Tools (`--allow-write-tools=true` — 3)
- `create_consumption_report`
- `publish_system_banner`
- `simulate_qos_burst`

## 4. Operational SRE Agent Skills (`skills/`)

Install or reference these `agentskills.io`-compliant workflows for consistent read-only SRE triage:

| Skill | Purpose |
|---|---|
| `skills/sarrera-cluster-health-summary/SKILL.md` | `HEALTHY` / `DEGRADED` / `STUCK` verdict per Node Pool, separating saturated pools from stuck schedulers. |
| `skills/sarrera-audit-quota-fairness/SKILL.md` | Deserved vs Allocated vs Borrowing audit, `STARVED` + `BORROWING` pairs, reclaimable slots. |
| `skills/sarrera-vram-utilization-overview/SKILL.md` | Idle loaded Ollama/Magnitude models wasting VRAM, P50/P95/P99 wait times, tier efficiency ranking. |
| `skills/sarrera-diagnose-failed-request/SKILL.md` | Correlates 3-Layer Policies, Guardrails DLP, QoS saturation, and Node Pool health. |
