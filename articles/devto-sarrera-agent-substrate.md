---
title: "Building a Sovereign AI Agent Substrate: Durable Runs, Human Approvals & Zero-Bypass Governance"
published: false
description: "What an AI Agent Substrate actually is, why bolting on heavyweight agent stacks breaks enterprise governance, and how we built a zero-dependency, non-root Agent Substrate inside Sarrera v1.12.0."
tags: ai, agents, security, opensource
canonical_url: https://github.com/Sarrera/sarrera/blob/main/docs/governance-rbac/agent-substrate.md
cover_image: https://raw.githubusercontent.com/Sarrera/sarrera/main/assets/cover-devto-agent-substrate.jpg
---

Over the past year, engineering teams running self-hosted LLMs have hit a clear inflection point.

Basic stateless chat (`prompt → response`) is a solved problem. What enterprises want next are **autonomous AI agents**: workflows that plan across multiple steps, query corporate documents, invoke external MCP tools, collaborate with humans on living artifacts, and run on schedules.

Yet the moment you move from stateless chat to autonomous agents, traditional LLM gateways hit a wall. That missing layer is what modern cloud-native architecture calls an **AI Agent Substrate**.

In this post, I'll explain what an Agent Substrate actually solves, why we chose **not** to bolt an external multi-repo agent platform onto **[Sarrera](https://github.com/Sarrera/sarrera)**, and how we built a **sovereign, zero-dependency, non-root Agent Substrate (`ai-agents`)** directly into **Sarrera v1.12.0**.

---

## 🧩 What Is an AI Agent Substrate?

An **Agent Substrate** is the durable execution and governance layer that sits between your LLM inference plane and your end-user applications.

A standard LLM gateway routes individual HTTP completions. An Agent Substrate solves four completely different problems:

1. **Durable Runs & Deterministic Replay**: Agents spend most of their lifecycle waiting on LLM responses, tool I/O, or human sign-off. If a worker restarts mid-run, you cannot re-execute side effects (like creating tickets or modifying files) twice.
2. **Action-Level Governance (`ToolRisk` & Human-in-the-Loop)**: Checking prompts for PII is no longer enough when an agent can *act*. Read-only math is `SAFE`; editing shared files is `MODERATE`; triggering production changes is `DESTRUCTIVE` and must pause cleanly for human approval.
3. **Structured Context & Collaborative Artifacts**: Dumping 80-page PDFs into a local 14B/32B model's context window destroys latency and VRAM. Agents need **outline-first document navigation** and **versioned artifacts** where human edits and agent rewrites reconcile instead of silently overwriting each other.
4. **Hardened Boundaries**: Giving an agent HTTP tool access without SSRF controls invites attacks against internal metadata endpoints (`169.254.169.254`), and running privileged `root` sandbox containers violates strict European security baselines (NIS2, DORA, ENS ALTA).

---

## ⚖️ Why We Built It Natively Instead of Wrapping an External Stack

While evaluating open-source agent substrate projects, we saw strong architectural ideas—especially around **effect journaling**, **human approval gates**, **outline-first document reading**, and **versioned artifact lineage**.

However, dropping an entire external agent stack next to Sarrera created unacceptable friction for enterprise self-hosters:

* **Massive Identity & Storage Duplication**: External stacks often mandate **Keycloak** and **SeaweedFS**, whereas Sarrera already ships **`ai-auth`** (Multi-AD/LDAP, TOTP MFA, HMAC-SHA256 sessions, per-portal RBAC) and **MinIO + PostgreSQL**.
* **Shadow Inference Bypass**: External runtimes want to talk directly to OpenAI or Ollama—completely bypassing Sarrera's **Pre-Inference Guardrails DLP**, **Smart Model Router (`sarrera-auto`)**, **QoS Priority Queues**, and **LiteLLM token quotas**.
* **Compliance Conflicts**: Several reference compose deployments require running code-interpreter containers as `root` with `SYS_ADMIN`, `cgroup: host`, and `seccomp=unconfined`—a non-starter under **ENS ALTA**, **NIS2**, and **ISO 27001**.

So in **Sarrera v1.12.0**, we adopted the *architectural primitives* of an Agent Substrate and implemented them natively in **`services/agents` (`ai-agents`)** using pure Python 3.12 stdlib + SQLite WAL, running strictly **non-root (`USER sarrera`, UID `10001`)**.

---

## 🏗️ Zero-Bypass Architecture in Sarrera v1.12.0

Every request into and out of the Agent Substrate stays inside Sarrera's security and observability perimeter:

```text
  [ Admin Portal / OpenAI SDK / Scheduled Cron / IDEs ]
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

Because `ai-agents` routes 100% of its LLM calls through `http://discovery:8001/v1` using the caller's Virtual API Key:
- Every reasoning step is screened by **Guardrails DLP** before hitting any GPU.
- Every step can leverage **`sarrera-auto`** to pick the best local model for tool calling, coding, or summarization.
- Every token spent by an autonomous agent is metered against the user's monthly **token quota** and traced in **Langfuse**.

---

## 🔑 Five Core Primitives Inside `ai-agents`

### 1. Deterministic SHA-256 Effect Journal & Execution Budgets
Before executing any tool at step `step_idx`, `substrate_engine.py` computes a deterministic idempotency key:

```python
effect_id = "eff_" + sha256(canonical_json({
    "run_id": run_id,
    "step_idx": step_idx,
    "tool_name": tool_name,
    "args": args,
}))[:24]
```

If a run is paused and resumed—or replayed after recovery—`execute_tool_with_journal` checks `effect_journal` first. Completed side effects return their recorded output immediately (**at-most-once execution**). Hard per-agent caps (`max_steps`, `max_tool_calls`, `max_tokens_per_run`) halt runaway loops with `status = "budget_exceeded"`.

### 2. `ToolRisk` Tiers & Human-in-the-Loop (`DurableApproval`)
Every tool in the catalog declares a risk tier:
- **`safe`**: `calculator` (strict Python `ast` arithmetic evaluator—zero `eval()`), `document_outline`, `document_read_section`, `document_search`, `memory_search`, `artifact_read`.
- **`moderate`**: `memory_save`, `artifact_write`, `mcp_http_call`.
- **`destructive`**: `change_ticket_exec` (or high-risk connectors).

When `risk >= agent.approval_threshold`, the run persists its full message state, pauses in `waiting_approval`, creates a pending request in the **Approvals (HITL)** inbox, and logs `AGENT_APPROVAL_REQUESTED` to Sarrera's tamper-evident SHA-256 SIEM chain. When an operator clicks **Approve & Resume** (`POST /approvals/<id>/decide`), the gated tool executes once, journals its `effect_id`, and resumes the ReAct loop.

### 3. Collaborative Versioned Artifacts (`HTTP 409 Conflict`)
When humans and agents edit the same specification or code artifact, last-write-wins silently destroys work.

Sarrera's artifact store tracks `current_version` and full `artifact_versions` lineage (`author_type: "human" | "agent"`). Both human saves in the Flutter portal and agent calls to `artifact_write` carry `expected_version`. If someone else updated the artifact in the meantime, the engine rejects the stale write with **HTTP `409 Conflict`** (`artifact_version_conflict`), returning the latest version and content for safe reconciliation.

### 4. Outline-First Document Navigation & SSRF-Hardened MCP Connectors
Instead of stuffing entire documents into prompts, agents inspect section headings and line spans with `document_outline`, then pull only the relevant slice via `document_read_section`.

External MCP/HTTP connectors registered in the substrate pass strict `validate_connector_url` SSRF validation: only `http://` and `https://` are allowed, while `localhost`, loopback (`127.0.0.0/8`, `::1`), embedded credentials, and cloud metadata endpoints (`169.254.169.254`, `metadata.google.internal`) are blocked.

### 5. GDPR Art. 17 Memory Erasure & OpenAI-Compatible API
Long-term user facts stored by agents can be wiped by subject at any time via `POST /memories/erase` (or directly from the Admin Portal), emitting an immutable `AGENT_MEMORY_ERASED` SIEM `CEF:0` audit record.

And any OpenAI-compatible client can invoke governed agents directly:

```bash
curl -s https://sarrera.local/admin/agents/v1/chat/completions \
  -H "Authorization: Bearer $SARRERA_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "agent/sarrera-analyst",
    "messages": [
      {"role": "user", "content": "Inspect the Sarrera runbook outline and summarize section 1."}
    ]
  }'
```

---

## 🖥️ Full Governance Console in the Sarrera Portal

In the Flutter Admin Portal (`/agents`), operators get four dedicated sections integrated into Sarrera's collapsible sidebar, 5 visual themes, and 4 languages (`en`, `es`, `eu`, `ca`):

1. **Agents & Connectors**: Global substrate policy, SIEM toggle, per-agent tool/budget/HITL threshold configuration, and SSRF-validated MCP connector management.
2. **Approvals (HITL)**: Real-time inbox of paused agent actions with masked argument previews, audit notes, and one-click **Approve & Resume** or **Reject**.
3. **Runs, Playground & Artifacts**: Test agents in deterministic **Dry-Run** mode or live via `discovery:8001/v1`, inspect SHA-256 `effect_id` traces, and co-edit versioned artifacts with full human/agent lineage.
4. **Schedules, Docs & GDPR Memory**: Recurring scheduled agent runs, outline-indexed workspace documents, and one-click GDPR Art. 17 subject memory erasure.

---

## 🚀 Try Sarrera v1.12.0

* **GitHub Repository**: [https://github.com/Sarrera/sarrera](https://github.com/Sarrera/sarrera)
* **Technical Spec (SPEC-004)**: [`spec/SPEC-agent-substrate.md`](https://github.com/Sarrera/sarrera/blob/main/spec/SPEC-agent-substrate.md)
* **Docker Hub Image**: `cloudresources/sarrera-agents:1.12.0` (`linux/amd64` & `linux/arm64`)

If you're building self-hosted enterprise AI platforms, I'd love to hear how you handle agent durability, human approvals, and zero-bypass DLP in your stack!
