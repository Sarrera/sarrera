# SPEC-004: Sarrera Sovereign Agent Substrate (`ai-agents`)

## Status
Approved — Current Release: `v1.14.0` (introduced in `v1.12.0`, expanded in `v1.13.0` and `v1.14.0`)

## Purpose & Architectural Context
Sarrera evolves from an **Enterprise Local AI Inference Gateway** into a **Sovereign Inference + Agent Substrate Platform**. Rather than deploying an external multi-repo stack that duplicates IAM (Keycloak), object storage (SeaweedFS), DLP, or observability, Sarrera introduces a native, zero-dependency **`ai-agents`** microservice (`services/agents`, port `8003`) that adapts proven Agent Substrate architectural patterns directly onto Sarrera's existing perimeter:

- **Identity & RBAC (`ai-auth` + Caddy `forward_auth`)**: Reuses Sarrera's Multi-AD/LDAP, TOTP MFA, HMAC-SHA256 sessions, and `allowed_portals` (`agents`) enforcement.
- **Zero-Bypass Inference (`ai-discovery:8001/v1`)**: 100% of LLM calls made by any agent flow through Sarrera's Guardrails DLP engine (`v1.9.0`), Smart Model Router (`v1.10.0`, `sarrera-auto`), QoS Priority Queue (`v1.7.0`), LiteLLM token quotas, and Langfuse tracing.
- **Compliance & Forensics (`NIS2 / DORA / RGPD / ENS ALTA / EU AI Act Art. 12`)**: Non-root container execution (`USER sarrera`, UID `10001`), no privileged `SYS_ADMIN` / `nsjail` host mounts, strict SSRF protection for MCP/HTTP connectors, GDPR Art. 17 memory erasure, and SHA-256 hash-chained SIEM `CEF:0` reporting (`POST /auth/compliance/internal-event`).

---

## Topology

```text
  [ Clients / Admin Portal / OpenAI SDK / IDEs ]
                       │
                       ▼
      ┌────────────────────────────────┐
      │   Reverse Proxy (Caddy v2)     │ :80 / :443
      │   + ai-auth forward_auth       │ :8002 (allowed_portals: agents)
      └────────────────┬───────────────┘
                       │ Trusted Headers (X-User-Email, X-User-Role, X-User-Groups)
                       ▼
      ┌────────────────────────────────┐
      │   ai-agents (Sarrera Substrate)│ :8003 (SQLite WAL in agents_data)
      │  • ReAct Loop + Effect Journal │
      │  • ToolRisk + DurableApproval  │
      │  • Versioned Artifacts (409)   │
      │  • Outline Docs + GDPR Memory  │
      │  • Scheduler + OpenAI /v1 API  │
      └───────┬────────────────┬───────┘
              │                │ POST /auth/compliance/internal-event
              │                ▼
              │         [ ai-auth :8002 ] ──► SHA-256 SIEM CEF:0 Log
              │
              │ OpenAI API (User Virtual Key / sarrera-auto)
              ▼
      ┌────────────────────────────────┐
      │   ai-discovery (Zero-Bypass)   │ :8001/v1/chat/completions
      │  DLP Guardrails -> Smart Router│
      │  -> QoS Queue -> LiteLLM ->    │
      │     Ollama Nodes + Langfuse    │
      └────────────────────────────────┘
```

---

## Core Primitives

### 1. Durable Runs & Deterministic Effect Journal
- Runs are persisted in SQLite WAL (`sarrera_agents.db`) with `thread_id`, optional `parent_thread_id`, `status` (`running`, `waiting_approval`, `completed`, `failed`, `cancelled`, `budget_exceeded`), and serialized conversational `state_json`.
- Before executing any tool at step `step_idx`, the engine computes a deterministic idempotency key:
  `effect_id = sha256(canonical_json({run_id, step_idx, tool_name, args}))`
- If `effect_id` already exists in `effect_journal` with status `completed`, the cached result is returned without re-executing side effects (at-most-once replay guarantee).
- Execution budgets (`max_steps`, `max_tool_calls`, `max_tokens_per_run`) are checked on every loop iteration; exceeding any bound terminates the run cleanly with `status = "budget_exceeded"`.

### 2. Risk-Tiered Tools (`ToolRisk`) & Human-in-the-Loop (`DurableApproval`)
Every tool carries a mandatory risk classification:
- `safe` (rank `0`): Deterministic, read-only or pure computation (`calculator`, `document_outline`, `document_read_section`, `document_search`, `memory_search`, `artifact_read`).
- `moderate` (rank `1`): Mutating workspace state or external governed reads (`memory_save`, `artifact_write`, `mcp_http_call`).
- `destructive` (rank `2`): High-impact operational actions (`change_ticket_exec`, or connectors tagged `destructive`).

Agents configure `approval_threshold` (`never` | `destructive` | `moderate` | `all`):
- When `risk_rank(tool) >= threshold_rank(agent)`, the engine records a `pending` row in `approvals`, pauses the run in `waiting_approval`, and emits `AGENT_APPROVAL_REQUESTED` to the SIEM.
- `POST /approvals/<id>/decide` (`approved` | `rejected`) records `decided_by`, `decision_note`, emits `AGENT_APPROVAL_DECIDED`, and either executes the gated tool (journaling its `effect_id`) and resumes the ReAct loop or injects the rejection into the thread so the agent can conclude safely.

### 3. Outline-First Document Intelligence
To avoid context-window bloat and reduce local GPU VRAM consumption, workspace documents are indexed by heading/section outline on ingestion:
1. `document_outline`: Returns section indices, headings, levels, and line spans (`start_line`..`end_line`).
2. `document_read_section`: Reads only the requested section range.
3. `document_search`: Performs targeted keyword search across workspace documents.

### 4. Collaborative Versioned Artifacts
- Artifacts (`artifacts` + `artifact_versions`) track `current_version`, `updated_by`, and `updated_by_type` (`human` | `agent`).
- Writes accept an optional `expected_version`. If `expected_version != current_version`, the service rejects the overwrite with **HTTP 409 Conflict** (`ArtifactConflictError`), returning `latest_version` and `current_content` so human portal edits and agent rewrites never silently clobber each other.

### 5. Long-Term Memory & GDPR Art. 17 Erasure
- Facts are stored per `subject` (`memories` table) with `category` and `source_run_id`.
- `POST /memories/erase` deletes all memory records for a given `subject` and records a tamper-evident `AGENT_MEMORY_ERASED` SIEM event for GDPR Art. 17 compliance.

### 6. Governed MCP / HTTP Connectors (SSRF-Hardened)
- External connectors (`connectors` table) are validated strictly by `validate_connector_url`:
  - Only `http://` and `https://` schemes are permitted.
  - Loopback (`127.0.0.0/8`, `::1`, `localhost`), link-local / cloud metadata (`169.254.0.0/16`), unspecified (`0.0.0.0`, `::`), and embedded credentials (`user:pass@host`) are rejected.

### 7. OpenAI-Compatible Agent Endpoint
- `GET /v1/models` exposes active agents as `agent/<slug>`.
- `POST /v1/chat/completions` accepts standard OpenAI chat payloads targeting `agent/<slug>` (or `sarrera-agent-default`) and delegates to `start_run`, returning an OpenAI-formatted completion with substrate metadata (`run_id`, `status`, `approval_id`).

---

## Service Port & Endpoints (`agents:8003`)
- **Internal Container**: `ai-agents` (`cloudresources/sarrera-agents:1.12.0`), port `8003`, persistent volume `agents_data:/data`.
- **Caddy Routes**:
  - `https://<domain>/admin/agents/*` -> `forward_auth auth:8002` -> `agents:8003`
  - `https://agents.<domain>/*` -> `forward_auth auth:8002 { uri /auth/verify?portal=agents&redirect=1 }` -> `agents:8003`

---

## Phased Roadmap & v1.14.0 Enhancements
- **v1.14.0 (Implemented — Durable Substrate & Routing Hardening)**:
  - **Append-Only Event Log (`run_events`, `GET /runs/<id>/events`)**: Sequential per-run audit timeline (`seq`, `kind`, `payload`, `ts`) emitted on lifecycle, compaction, offloading, delegation, and approval transitions.
  - **Deterministic Sliding-Window Context Compaction (`compact_messages`)**: Summarizes intermediate turns above `context_compaction_chars` while keeping system prompt, initial user goal, and recent turns intact.
  - **Data-by-Reference Tool Result Offloading (`tool_blobs`, `blob_inspect`, `code_sandbox_eval(input_handles=...)`)**: Oversized tool results (> `max_inline_result_bytes`) are persisted to `tool_blobs`, replaced by lightweight `handle://blob_...` envelopes in context, and injected cleanly into the isolated `python -I` sandbox as `DATA`.
  - **Hierarchical Subagent Swarms with Sub-Budgets (`delegate_subagent`, `sarrera-supervisor`)**: Enforces depth <= 2, prevents self-delegation, caps child steps/tokens/USD cost to parent remaining capacity, and records `parent_run_id`.
  - **Spend Ceiling & Egress Allowlist (`max_cost_usd`, `egress_allowed_domains`)**: Tracks `estimated_cost_usd` per run and optionally constrains outbound MCP HTTP calls to approved corporate domains with `AGENT_EGRESS_BLOCKED` SIEM alerts.
  - **KV-Cache Sticky Session Routing (`services/discovery/router_engine.py`)**: `ai-agents` passes `X-Sarrera-Session-Id` (`thread_id`) so `sarrera-auto` applies a bounded sticky score boost (`kv_sticky_boost`, `kv_sticky_ttl_sec`) and reports `X-Sarrera-Router-KV-Sticky: hit|miss`.
- **Phase 4 (`v2.0`)**: Dedicated, network-isolated worker node for ephemeral code execution (`gVisor` / rootless microVM), keeping the Sarrera control plane strictly non-root and ENS ALTA compliant.
