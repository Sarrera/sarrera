# Sovereign Agent Substrate (`ai-agents`)

> [!NOTE] **Available since v1.12.0.**

Sarrera includes a native, zero-dependency **Agent Substrate** (`services/agents`, container `ai-agents` on port `8003`) that turns Sarrera from an LLM inference gateway into a **sovereign enterprise runtime for autonomous agents**.

---

## 1. Zero-Bypass Topology

Every LLM inference call executed by an agent routes strictly through Sarrera's unified `/v1/*` Gatekeeper (`http://discovery:8001/v1`):

```text
User / Admin Portal / OpenAI SDK
  │
  ▼
Caddy + ai-auth (forward_auth, allowed_portals: agents)
  │
  ▼
ai-agents (:8003, SQLite WAL in agents_data)
  ├── Durable ReAct Loop + SHA-256 Effect Journal
  ├── ToolRisk Gating + Human-in-the-Loop Approvals
  ├── Versioned Artifacts (HTTP 409 optimistic concurrency)
  ├── Outline-First Workspace Documents + GDPR Art. 17 Memory
  └── POST /auth/compliance/internal-event ──▶ SHA-256 SIEM CEF:0
  │
  ▼ (Zero-Bypass OpenAI API)
ai-discovery (:8001/v1/chat/completions)
  └── Guardrails DLP ─▶ Smart Model Router (sarrera-auto) ─▶ QoS ─▶ LiteLLM ─▶ Ollama + Langfuse
```

---

## 2. Core Substrate Primitives

1. **Durable Runs & Deterministic Effect Journal**:
   - Every tool invocation computes `effect_id = sha256(canonical_json({run_id, step_idx, tool_name, args}))`.
   - Replaying or resuming a run checks `effect_journal` first so completed side effects execute **at most once**.
   - Budgets (`max_steps`, `max_tool_calls`, `max_tokens_per_run`) halt runaway loops cleanly with `status = "budget_exceeded"`.
2. **ToolRisk Classification & Human-in-the-Loop (`DurableApproval`)**:
   - Tools are classified as `safe` (`calculator`, `document_outline`, `document_read_section`, `document_search`, `memory_search`, `artifact_read`), `moderate` (`memory_save`, `artifact_write`, `mcp_http_call`), or `destructive` (`change_ticket_exec`).
   - When `risk >= agent.approval_threshold`, the run suspends in `waiting_approval`, records a pending approval request, emits `AGENT_APPROVAL_REQUESTED` to the SIEM, and resumes on `POST /approvals/<id>/decide`.
3. **Collaborative Versioned Artifacts**:
   - Human edits in the portal and agent writes via `artifact_write` share an explicit `expected_version` contract. Stale writes fail with **HTTP 409 Conflict** (`artifact_version_conflict`) instead of silently overwriting work.
4. **Outline-First Document Navigation**:
   - Agents inspect section indices (`document_outline`) and fetch only the required lines (`document_read_section`), keeping prompt sizes small on local GPUs.
5. **SSRF-Hardened MCP / HTTP Connectors**:
   - External connector URLs must use `http://` or `https://` and are blocked from targeting loopback (`127.0.0.0/8`, `::1`, `localhost`), link-local / cloud metadata (`169.254.0.0/16`), or embedded credentials.
6. **GDPR Art. 17 Memory Erasure & EU Compliance**:
   - `POST /memories/erase` removes all long-term facts for a subject and logs `AGENT_MEMORY_ERASED` in Sarrera's tamper-evident SHA-256 SIEM chain.
   - `services/agents/Dockerfile` runs strictly non-root (`USER sarrera`, UID `10001`) with no privileged host mounts (`ENS ALTA` / `NIS2` compliant).

---

## 3. OpenAI-Compatible Endpoint

`ai-agents` exposes active governed agents as standard OpenAI models:
- `GET /admin/agents/v1/models` -> lists `agent/sarrera-analyst`, `agent/sarrera-coder`, `agent/sarrera-ops`, etc.
- `POST /admin/agents/v1/chat/completions` -> executes `start_run` and returns an OpenAI-compatible response including `sarrera_substrate` run metadata.
