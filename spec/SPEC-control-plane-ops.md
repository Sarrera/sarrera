# SPEC-005: Control Plane Operations, Node Pools, 3-Layer Policies & MCP Server

> [!NOTE] **Available since v1.16.0.**

## 1. Objective & Provenance
This specification defines Sarrera's v1.16.0 Control Plane upgrade, adapting the highest-leverage management, observability, governance, and AI-operator patterns from **NVIDIA Run:ai (`dsx-ai-factory/run-ai`)** to Sarrera's zero-Kubernetes Docker Compose + Ollama/Magnitude/LiteLLM architecture.

## 2. Subsystems & Service Ownership

| Subsystem | Service / Module | Persistence | Key Endpoints |
|---|---|---|---|
| **Service Accounts (M2M)** | `services/auth/ops_engine.py` | `/data/sarrera_ops_state.json` | `/auth/service-accounts{,/update,/rotate,/delete}` |
| **Notifications & Banners** | `services/auth/ops_engine.py` | `/data/sarrera_ops_state.json` | `/auth/notifications/{config,smtp,smtp/verify,webhooks*,banners*,internal-dispatch}`, `/auth/banners/active` |
| **Async CSV Reports** | `services/auth/ops_engine.py` | `/data/reports/*.csv` | `/auth/reports{,/delete,/<id>/download}` |
| **Node Pools & Fair-Share** | `services/discovery/pools_analytics_engine.py` | `/data/sarrera_pools_config.json` | `/pools{,/delete}`, `/analytics/quota-fairness` |
| **Efficiency & Health** | `services/discovery/pools_analytics_engine.py` | In-memory ring buffers | `/analytics/efficiency`, `/analytics/cluster-health` |
| **VRAM Sizing Calculator** | `services/discovery/pools_analytics_engine.py` | Stateless | `POST /models/size-estimate` |
| **3-Layer Governance Policies** | `services/discovery/policy_engine.py` | `/data/sarrera_policies_config.json` | `/policies{,/delete,/evaluate}` + inline `/v1/chat/completions` enforcement |
| **MCP Server (`ai-mcp`)** | `services/mcp/server.py` | Stateless (non-root `USER sarrera`) | `:8004/mcp`, `:8004/health`, `/admin/mcp*` (`forward_auth`) |
| **SRE Agent Skills** | `skills/sarrera-*/SKILL.md` | Git-versioned (`agentskills.io`) | Invoked over MCP read-only tools |

## 3. Security Invariants
1. **Zero plaintext M2M secrets**: Service Account tokens (`sarrera_sa_<48hex>`) are SHA-256 hashed at rest (`hmac.compare_digest` verification) and shown once on create/rotate.
2. **SSRF protection**: Outbound webhook and SMTP verification reject non-`http`/`https` schemes and link-local/cloud metadata IPs (`169.254.169.254`).
3. **Read-only MCP by default**: `sarrera-mcp-server` defaults to `--allow-write-tools=false` (12 read-only tools exposed; 3 write tools hidden and rejected unless opted in).
4. **Edge authentication**: Caddy enforces `forward_auth auth:8002 /auth/verify` on `/admin/mcp*`, accepting both `sarrera_session` cookies and `Authorization: Bearer sarrera_sa_...` tokens.
5. **Non-root container**: `services/mcp/Dockerfile` runs as unprivileged `USER sarrera`.
6. **Zero external Python dependencies**: All engines use Python standard library only (Python 3.9+ compatible).

## 4. 3-Layer Policy Resolution Semantics
Scopes evaluate general → specific: `global` → `group:<id>` → `tier:<id>` → `user:<id>`:
- **Rules (hard constraints)**: strictest constraint wins (`min` for `max_tokens_cap`, `max_temperature`, `max_agent_steps`; union for `forbidden_models`; intersection for `allowed_pools`).
- **Defaults (modifiable suggestions)**: most-specific scope wins (`default_model`, `default_temperature`, `default_max_tokens`).
- **Imposed Assets (mandatory injection)**: concatenated `imposed_system_prompt`, union of `imposed_mcp_connectors`, and strictest `imposed_dlp_preset`.

## 5. Verification Gates
- Unit test suites across `services/auth/test_ops_engine.py`, `services/discovery/test_*.py`, `services/agents/test_*.py`, and `services/mcp/test_mcp_server.py`.
- `flutter analyze --no-fatal-infos` (0 errors) and `./scripts/build-portal.sh`.
