# Sovereign Agent Substrate (`ai-agents`)

> [!NOTE] **Available since v1.12.0.**

Sarrera includes a native, zero-dependency **Sovereign Agent Substrate** (`services/agents`, container `ai-agents` on port `8003`) that turns Sarrera from an LLM inference gateway into a **production runtime for autonomous AI agents**.

Instead of duplicating identity (Keycloak), object storage (SeaweedFS), or deploying privileged `root` sandbox containers, `ai-agents` runs strictly **non-root (`USER sarrera`, UID `10001`)**, persists durable state in SQLite WAL (`agents_data`), and routes **100% of LLM inference** through Sarrera's zero-bypass pipeline (`ai-discovery:8001/v1`).

---

## 1. Zero-Bypass Topology

```text
  [ Admin Portal (/agents) / OpenAI SDK / Scheduled Tasks / IDEs ]
                               │
                               ▼
            ┌──────────────────────────────────────┐
            │   Caddy Edge + ai-auth forward_auth  │ :443 / :8002
            │   (MFA, LDAP, allowed_portals: agents│
            └──────────────────┬───────────────────┘
                               │ Trusted Identity Headers (sanitized)
                               ▼
            ┌──────────────────────────────────────┐
            │  ai-agents (:8003) — Agent Substrate │
            │  • Durable ReAct Loop + Budgets      │
            │  • SHA-256 Effect Journal            │
            │  • ToolRisk + Human Approval Gates   │
            │  • Versioned Artifacts (HTTP 409)    │
            │  • Outline Docs + GDPR Art.17 Memory │
            └────────┬────────────────────┬────────┘
                     │                    │ POST /auth/compliance/internal-event
                     │                    ▼
                     │            [ SHA-256 SIEM CEF:0 ]
                     │
                     │ OpenAI API (User Virtual Key / sarrera-auto)
                     ▼
            ┌──────────────────────────────────────┐
            │    ai-discovery (:8001) Zero-Bypass  │
            │  1. Guardrails Prompt DLP (23 rules) │
            │  2. Smart Model Router (7 intents)   │
            │  3. QoS Priority Queue               │
            │  4. LiteLLM ─▶ Ollama ─▶ Langfuse    │
            └──────────────────────────────────────┘
```

---

## 2. Core Primitives & `ToolRisk` Matrix

1. **Durable Runs & Deterministic Effect Journal**:
   - Every tool invocation computes `effect_id = "eff_" + sha256(canonical_json({run_id, step_idx, tool_name, args}))[:24]`.
   - Replaying or resuming a run checks `effect_journal` first so completed side effects execute **at most once**.
   - Per-agent budgets (`max_steps`, `max_tool_calls`, `max_tokens_per_run`) halt runaway loops with `status = "budget_exceeded"`.
2. **Built-In Tool Catalog (`ToolRisk`)**:

| Tool | Risk Tier | Description |
| :--- | :--- | :--- |
| `calculator` | `safe` | Deterministic Python `ast` arithmetic evaluator (`round`, `abs`, `min`, `max` — never `eval()`). |
| `document_outline` | `safe` | Returns heading/section indices and line ranges of workspace documents without dumping full text. |
| `document_read_section` | `safe` | Reads only the requested section index from a workspace document. |
| `document_search` | `safe` | Hybrid Lexical + 3-gram Vector Cosine RRF search across indexed document chunks. |
| `memory_search` | `safe` | Searches stored long-term facts for the current `actor` subject. |
| `artifact_read` | `safe` | Reads current version and metadata of a collaborative artifact. |
| `sql_query_readonly` | `safe` | Executes read-only `SELECT` / `WITH` SQL queries on governed analytics datasets (`PRAGMA query_only = ON`). |
| `blob_inspect` | `safe` | *(v1.14.0+)* Inspects offloaded large tool results by `handle://blob_...` in bounded slices (data-by-reference). |
| `memory_save` | `moderate` | Stores a durable fact in the user's long-term governed memory. |
| `artifact_write` | `moderate` | Creates or updates a versioned artifact using optimistic concurrency (`expected_version`). |
| `code_sandbox_eval` | `moderate` | Runs AST-validated Python analysis inside an isolated `python -I` subprocess with `resource.setrlimit` and optional `input_handles` (`DATA`). |
| `delegate_subagent` | `moderate` | *(v1.14.0+)* Delegates a bounded subtask from `sarrera-supervisor` to a specialist agent under strict sub-budgets. |
| `mcp_http_call` | `moderate` *(or connector risk)* | Invokes an SSRF-validated (and optional `egress_allowed_domains` restricted) MCP/HTTP connector endpoint (`JSON-RPC 2.0`) with gateway-injected credentials. |
| `change_ticket_exec` | `destructive` | Governed operational change tool requiring Human-in-the-Loop approval when `risk >= threshold`. |

---

## 3. Practical Examples (cURL, Python & OpenAI SDK)

> [!TIP]
> All examples below are also automated end-to-end in [`examples/agent_substrate_quickstart.py`](../../examples/agent_substrate_quickstart.py). You can run it locally with zero infrastructure (`python3 examples/agent_substrate_quickstart.py --local`) or against your live Sarrera cluster (`--base-url https://sarrera.local/admin/agents`).

### Example 1: Invoke a Governed Agent via the OpenAI-Compatible API

Any OpenAI SDK client or `curl` call can invoke Sarrera's seeded agents (`agent/sarrera-analyst`, `agent/sarrera-coder`, `agent/sarrera-ops`):

```bash
# List available governed agents as OpenAI models
curl -sk https://sarrera.local/admin/agents/v1/models \
  -H "Cookie: sarrera_session=$SARRERA_SESSION"

# Run sarrera-analyst (set "dry_run": true to test deterministically without GPU)
curl -sk https://sarrera.local/admin/agents/v1/chat/completions \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Authorization: Bearer $SARRERA_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "agent/sarrera-analyst",
    "messages": [
      {"role": "user", "content": "Calcula 1250 * 21 + 450 para el presupuesto mensual"}
    ],
    "dry_run": true
  }'
```

Using the official Python `openai` SDK:

```python
from openai import OpenAI

client = OpenAI(
    base_url="https://sarrera.local/admin/agents/v1",
    api_key="sk-your-virtual-api-key",
)

resp = client.chat.completions.create(
    model="agent/sarrera-analyst",
    messages=[{"role": "user", "content": "Summarize section 1 of the enterprise runbook."}],
)
print(resp.choices[0].message.content)
```

---

### Example 2: Create a Custom Governed Agent with Budgets

```bash
curl -sk https://sarrera.local/admin/agents/agents \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Compliance Auditor",
    "slug": "compliance-auditor",
    "model": "sarrera-auto",
    "system_prompt": "Inspect runbook sections before answering and persist reports as versioned artifacts.",
    "allowed_tools": ["calculator", "document_outline", "document_read_section", "artifact_write"],
    "approval_threshold": "moderate",
    "max_steps": 6,
    "max_tool_calls": 8,
    "max_tokens_per_run": 24000
  }'
```

---

### Example 3: Human-in-the-Loop (`DurableApproval`) Pause & Resume

When `sarrera-ops` (`approval_threshold: "moderate"`) attempts `change_ticket_exec` (`DESTRUCTIVE`), the run suspends in `waiting_approval`, records a pending approval, and logs `AGENT_APPROVAL_REQUESTED` to the SHA-256 SIEM:

```bash
# 1. Trigger a run that hits a destructive tool
RUN_JSON=$(curl -sk https://sarrera.local/admin/agents/runs \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "agent_slug": "sarrera-ops",
    "prompt": "Desplegar reload de workers en sarrera-node-2",
    "dry_run": true
  }')
echo "$RUN_JSON"
# -> status: "waiting_approval", approvals[0].id: "apr_..."

# 2. List pending approvals in the HITL inbox
curl -sk "https://sarrera.local/admin/agents/approvals?status=pending" \
  -H "Cookie: sarrera_session=$SARRERA_SESSION"

# 3. Approve and resume the suspended run (executes tool once & completes ReAct loop)
curl -sk https://sarrera.local/admin/agents/approvals/apr_REPLACE_ME/decide \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "decision": "approved",
    "note": "Verified maintenance window with SecOps"
  }'

# 4. Inspect the Effect Journal & SSE event stream
curl -sk https://sarrera.local/admin/agents/runs/run_REPLACE_ME/stream \
  -H "Cookie: sarrera_session=$SARRERA_SESSION"
```

---

### Example 4: Collaborative Versioned Artifacts & Optimistic Concurrency (`HTTP 409`)

Human portal edits and agent `artifact_write` calls share `expected_version` so neither silently overwrites the other:

```bash
# 1. Human creates v1
curl -sk https://sarrera.local/admin/agents/artifacts \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "id": "art_nis2_checklist",
    "title": "NIS2 Readiness Checklist",
    "content": "# NIS2 Checklist\n- [x] TLS 1.3 Caddy\n",
    "author_type": "human",
    "summary": "Initial human draft"
  }'

# 2. Agent updates v1 -> v2
curl -sk https://sarrera.local/admin/agents/artifacts \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "id": "art_nis2_checklist",
    "content": "# NIS2 Checklist\n- [x] TLS 1.3 Caddy\n- [x] SHA-256 SIEM\n",
    "author_type": "agent",
    "expected_version": 1,
    "summary": "Agent added SIEM verification"
  }'

# 3. Stale write with expected_version=1 fails safely with HTTP 409 Conflict!
curl -isk https://sarrera.local/admin/agents/artifacts \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "id": "art_nis2_checklist",
    "content": "Stale overwrite",
    "author_type": "human",
    "expected_version": 1
  }'
# -> HTTP/1.1 409 Conflict {"error": "artifact_version_conflict", "latest_version": 2, ...}
```

---

### Example 5: Outline-First Document Navigation

```bash
# 1. Index a Markdown document (automatically parsed into line-bounded sections)
curl -sk https://sarrera.local/admin/agents/documents \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "title": "Disaster Recovery Runbook",
    "filename": "drp-runbook.md",
    "content": "# Overview\nRPO 15m.\n## Failover Steps\n1. Promote replica.\n2. Verify Caddy.\n"
  }'

# 2. Fetch the outline without downloading full text
curl -sk https://sarrera.local/admin/agents/documents/doc_runbook/outline \
  -H "Cookie: sarrera_session=$SARRERA_SESSION"
```

---

### Example 6: SSRF-Hardened MCP / HTTP Connectors

```bash
# Valid corporate HTTPS connector -> HTTP 200
curl -sk https://sarrera.local/admin/agents/connectors \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Internal Jira MCP",
    "kind": "mcp_http",
    "base_url": "https://mcp.corp.example/rpc",
    "risk": "moderate"
  }'

# Cloud metadata / loopback SSRF attempt -> HTTP 400 Rejected
curl -sk https://sarrera.local/admin/agents/connectors \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Blocked SSRF Test",
    "base_url": "http://169.254.169.254/latest/meta-data"
  }'
```

---

### Example 7: Scheduled Runs & GDPR Art. 17 Memory Erasure

```bash
# 1. Schedule a recurring run every 60 minutes
curl -sk https://sarrera.local/admin/agents/schedules \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Hourly Compliance Check",
    "agent_id": "sarrera-analyst",
    "prompt": "Obtén el outline del documento runbook corporativo",
    "interval_minutes": 60
  }'

# 2. Save a long-term fact for a user subject
curl -sk https://sarrera.local/admin/agents/memories \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{
    "subject": "maria@corp.es",
    "category": "preference",
    "fact": "Prefers bilingual ES/EN executive summaries"
  }'

# 3. GDPR Art. 17 Right-to-Erasure (deletes all facts & logs AGENT_MEMORY_ERASED in SIEM)
curl -sk https://sarrera.local/admin/agents/memories/erase \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"subject": "maria@corp.es"}'
```

---

### Example 8: Binary Upload (PDF/DOCX/XLSX), Hybrid RRF Search, Sandbox & Read-Only SQL *(v1.13.0+)*

> [!NOTE] **Available since v1.13.0.** Open WebUI and IDEs automatically discover `agent/<slug>` models via `GET /v1/models` on `discovery:8001` and stream OpenAI SSE chunks through Guardrails DLP.

```bash
# 1. Hybrid Lexical + Vector RRF Search across uploaded PDF/DOCX/XLSX/Markdown chunks
curl -sk https://sarrera.local/admin/agents/documents/search \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"query": "Zero bypass Caddy TLS", "top_k": 5}'

# 2. Isolated Python Sandbox (AST allowlist + python -I subprocess)
curl -sk https://sarrera.local/admin/agents/sandbox/eval \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"code": "import statistics\nprint(round(statistics.mean([185, 210, 340]), 2))"}'

# 3. Governed Read-Only SQL Analytics (PRAGMA query_only = ON)
curl -sk https://sarrera.local/admin/agents/datasets/query \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"sql": "SELECT node, tier, requests FROM ds_sarrera_sla_metrics ORDER BY requests DESC"}'

# 4. Branch (Fork) an existing run thread
curl -sk https://sarrera.local/admin/agents/runs/run_REPLACE_ME/fork \
  -H "Cookie: sarrera_session=$SARRERA_SESSION" \
  -H "Content-Type: application/json" \
  -d '{"prompt": "Now compute the cost delta at 15% growth", "dry_run": true}'
```

---

## 3.9 Durable Substrate Upgrades & Public Benchmark Alignment (`v1.14.0`)

> [!NOTE] **Available since v1.14.0.**

Sarrera `v1.14.0` incorporates key durable runtime primitives documented in public agent substrate architectures (`agent-substrate.com/docs`) and KV-cache-aware inference routing (`llm-d`), delivered with zero external broker dependencies:

1. **Append-Only Event Log (`GET /runs/<id>/events`)**: Every state transition (`run_started`, `context_compacted`, `tool_executed`, `blob_offloaded`, `subagent_delegated`, `approval_paused`, `approval_decided`, `budget_ceiling_reached`, `run_completed`) is appended with monotonic sequence numbers in `run_events`.
2. **Sliding-Window Context Compaction**: Intermediate multi-turn histories exceeding `context_compaction_chars` are deterministically summarized while preserving the system prompt, initial request, and recent turns.
3. **Data-by-Reference Tool Chaining (`tool_blobs`, `blob_inspect`, `code_sandbox_eval`)**: Tool outputs exceeding `max_inline_result_bytes` offload to `tool_blobs` and pass lightweight `handle://blob_...` pointers into the LLM prompt and directly into the sandboxed `DATA` dictionary.
4. **Hierarchical Supervisor Orchestration (`sarrera-supervisor`, `delegate_subagent`)**: Enables parent-to-child delegation with enforced `depth <= 2`, anti-self-delegation, and strict remaining sub-budgets (`max_steps`, `max_tokens`, `max_cost_usd`).
5. **USD Spend Ceilings & Egress Domain Allowlist**: Halts runaway loops cleanly at `max_cost_usd` and restricts outbound `mcp_http_call` traffic to `egress_allowed_domains` when configured.
6. **KV-Cache Sticky Session Routing (`X-Sarrera-Session-Id`)**: `Smart Model Router` preserves model/node affinity across multi-turn agent sessions within `kv_sticky_ttl_sec`, emitting `X-Sarrera-Router-KV-Sticky: hit|miss`.

| Architectural Dimension | External Cluster Substrate (`agent-substrate.com/docs` / K8s) | Sarrera Sovereign Substrate (`v1.14.0`) |
| :--- | :--- | :--- |
| **Control Plane & Storage** | External PostgreSQL + Redis + Qdrant + SeaweedFS | Embedded zero-dependency SQLite WAL (`sarrera_agents.db`) + MinIO S3 archival |
| **IAM & Zero-Bypass Perimeter** | External OIDC / Gateway integration | Native `ai-auth` (MFA, LDAP/AD, RBAC) + Caddy `forward_auth` + 23-rule DLP |
| **Code Isolation** | Ephemeral containers / microVMs (`SYS_ADMIN` / Firecracker) | Strict non-root `USER sarrera` + AST allowlist + isolated `python -I` (`env={}`, `setrlimit`) |
| **Multi-Turn Context & Tool Payloads** | Sliding-window compaction + data-by-reference handles | `compact_messages` + `tool_blobs` (`handle://blob_...`) + sandbox `DATA` injection |
| **Subagent Governance & Routing** | Orchestrator sub-budgets + `llm-d` KV-cache routing | `delegate_subagent` sub-budgets + USD spend caps + `X-Sarrera-Session-Id` sticky routing |
| **EU Regulatory Readiness** | Custom assembly required | Built-in GDPR Art. 17 erasure, SHA-256 SIEM `CEF:0`, NIS2/DORA/ENS/CRA SBOM |

---

## 4. API Endpoint Reference (`/admin/agents/*` or `https://agents.<domain>/*`)

| Method | Path | Purpose |
| :--- | :--- | :--- |
| `GET` | `/health`, `/status` | Service health & full substrate snapshot (KPIs, agents, approvals, runs, artifacts, docs, memories, schedules). |
| `GET`/`POST` | `/policy` | Read or update global substrate policy (`enabled`, `default_model`, `default_approval_threshold`, `siem_enabled`, caps). |
| `GET`/`POST` | `/agents`, `/agents/delete` | List, create/update, or delete governed agents. |
| `GET` | `/tools` | List built-in `TOOL_CATALOG` with `ToolRisk` tiers and JSON schemas. |
| `GET`/`POST` | `/connectors`, `/connectors/delete` | Manage SSRF-validated MCP/HTTP connectors. |
| `GET`/`POST` | `/runs`, `/runs/<id>`, `/runs/<id>/events`, `/runs/<id>/stream`, `/runs/<id>/fork`, `/runs/<id>/cancel` | Start runs, inspect Effect Journal & append-only `run_events`, stream SSE events, branch threads, or cancel runs. |
| `GET` | `/blobs/<id>` | Inspect metadata and payload for an offloaded data-by-reference `tool_blobs` record. |
| `GET`/`POST` | `/approvals`, `/approvals/<id>/decide` | Inspect HITL inbox and approve/reject suspended executions. |
| `GET`/`POST` | `/artifacts`, `/artifacts/<id>` | Manage collaborative versioned artifacts (`409` on stale `expected_version`). |
| `GET`/`POST` | `/documents`, `/documents/upload`, `/documents/search`, `/documents/<id>/outline`, `/documents/delete` | Index Markdown or binary docs (PDF/DOCX/XLSX/PPTX/ODT/HTML/CSV) with MinIO S3 archival & hybrid RRF search. |
| `GET`/`POST` | `/datasets`, `/datasets/query`, `/datasets/delete` | Import CSV/JSON datasets and run governed read-only SQL queries. |
| `POST` | `/sandbox/eval` | Run AST-validated Python analysis inside an isolated `python -I` subprocess. |
| `GET`/`POST` | `/memories`, `/memories/delete`, `/memories/erase` | Query, store, delete, or GDPR Art. 17 erase subject memories. |
| `GET`/`POST` | `/schedules`, `/schedules/<id>/trigger`, `/schedules/delete` | Manage and manually trigger recurring agent tasks. |
| `GET`/`POST` | `/v1/models`, `/v1/chat/completions` | OpenAI-compatible API (JSON & SSE streaming) exposing `agent/<slug>` models (also merged into `discovery:8001/v1/models`). |
