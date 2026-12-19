---
title: "Bringing NVIDIA Run:ai Control Plane Ideas to Docker Compose: Node Pools, Fair-Share Borrowing, 3-Layer Policies & Read-Only MCP"
published: false
description: "How we studied NVIDIA Run:ai's open-source Kubernetes control plane and adapted its best GPU efficiency, fair-share quota, 3-layer policy, async reporting, and read-only MCP/SRE skill patterns into Sarrera v1.16 — without needing Kubernetes."
tags: ai, devops, docker, opensource
canonical_url: https://github.com/Sarrera/sarrera/blob/main/docs/operations/control-plane-ops.md
cover_image: https://raw.githubusercontent.com/Sarrera/sarrera/main/assets/cover-devto-control-plane-ops.jpg
---

Running a single Ollama container on a dev box is easy.

Running a **shared, multi-team local AI inference platform** across heterogeneous GPUs and CPUs—without over-provisioning hardware, starving priority teams, or leaving operators completely blind—is where things get interesting.

When we inspected **[NVIDIA Run:ai (`dsx-ai-factory/run-ai`)](https://github.com/dsx-ai-factory/run-ai)**, the open-source AI workload orchestration platform for Kubernetes, one thing stood out immediately: Run:ai's **Control Plane** solves real operational headaches that *every* shared LLM platform runs into—even if you never touch Kubernetes.

In **Sarrera v1.16.0** (and the live-cluster polish in **v1.16.1**), we adapted the highest-leverage management, efficiency, governance, and AI-operator ideas from Run:ai directly into **[Sarrera](https://github.com/Sarrera/sarrera)**—keeping our stack **100% Docker Compose, zero external Python dependencies, non-root, and Kubernetes-free**.

---

## ⚖️ What We Borrowed from NVIDIA Run:ai—and What We Left Out

Before writing a line of code, we drew a strict boundary between **control-plane wisdom** (universal) and **Kubernetes scheduling machinery** (overkill for Docker Compose inference hubs):

| Area | Adopted into Sarrera v1.16 | Intentionally Skipped |
| :--- | :--- | :--- |
| **Efficiency & Dashboards** | Separate *allocated* capacity from *real* utilization: Idle VRAM detection, P50/P95/P99 wait-time histograms, tier ranking, `HEALTHY / DEGRADED / STUCK` verdicts | Multi-cluster K8s federation dashboards |
| **Quotas & Topology** | Logical **Node Pools** (`Deserved / Limit / Weight`), **Over-Quota Borrowing & Reclaim**, pre-pull **VRAM Sizing Calculator** | `kai-scheduler`, CRDs, `PyTorchJob`, `RayJob` |
| **Governance** | **3-Layer Policies** (`Rules` / `Defaults` / `Imposed Assets`) + dedicated **M2M Service Accounts** | K8s admission webhooks & PVCs |
| **Operations** | **SMTP Verify**, **Slack/Webhooks**, global **System Banners**, async **CSV Reports**, 7-step **Guided Tour** | GPU SM-sharing / MPS pod-level slicing |
| **AI Operators** | **Read-only-by-default `sarrera-mcp-server`** + 4 `agentskills.io` **SRE Diagnostic Skills** | Cluster operator mutating pods |

The result gives mid-size engineering teams and regulated enterprises **90% of Run:ai's day-2 operational ergonomics** in a lightweight stack you can deploy with `docker compose up -d`.

---

## 🏗️ Control Plane Architecture in Sarrera v1.16

Every new subsystem lives cleanly inside Sarrera's existing zero-bypass perimeter:

```text
   [ Flutter Web Control Panel / Open WebUI / IDEs / AI Operators (MCP) ]
                                    │
                                    ▼
         ┌─────────────────────────────────────────────────────┐
         │      Caddy Edge Proxy (:443) + forward_auth         │
         │  Accepts HttpOnly session OR Bearer sarrera_sa_...  │
         └──────┬───────────────────┬───────────────────┬──────┘
                │                   │                   │
                ▼                   ▼                   ▼
   ┌────────────────────┐ ┌────────────────────┐ ┌────────────────────┐
   │   ai-auth (:8002)  │ │ai-discovery (:8001)│ │   ai-mcp (:8004)   │
   │  • Service Accts   │ │  • Node Pools &    │ │  • Read-Only MCP   │
   │    (SHA-256 M2M)   │ │    Fair-Share QoS  │ │    (12 read / 3    │
   │  • SMTP Verify +   │ │  • Idle VRAM & P95 │ │     opt-in write)  │
   │    Slack/Webhooks  │ │  • VRAM Sizing     │ │  • non-root USER   │
   │  • System Banners  │ │  • 3-Layer Policy  │ │  • 4 SRE Skills    │
   │  • Async CSV Rpts  │ │  • DLP & Router    │ │    (agentskills)   │
   └────────────────────┘ └─────────┬──────────┘ └────────────────────┘
                                    │
                                    ▼
                [ LiteLLM ─▶ Ollama / Magnitude ─▶ Langfuse ]
```

---

## 🚀 The 7 New Capabilities (and Why They Matter)

### 1. Separating *Allocated Capacity* from *Real Efficiency*
Most dashboards only tell you how many requests hit a node. Run:ai's Dashboard v2 asks a much sharper question: **are held GPUs actually computing, or sitting idle?**

In Sarrera v1.16:
- **Idle Allocated VRAM**: inspects live loaded models (`/api/ps` on Ollama / Magnitude), compares against last dispatch time, and flags models occupying VRAM without active traffic (`idle_vram_gb`, `vram_waste_percent`).
- **Queue Wait-Time Percentiles**: records per-tier ring buffers and exposes **`avg`, `P50`, `P95`, `P99`**, plus histogram buckets (`<1s`, `1-5s`, `5-15s`, `15-60s`, `>60s`).
- **Per-Pool Health Verdicts**: returns **`HEALTHY`**, **`DEGRADED`**, or **`STUCK`** per Node Pool—explicitly separating a pool that is simply full (`pool_saturated`) from a stuck scheduler (`scheduler_stuck`) or offline worker (`nodes_offline`).
- **Tier Efficiency Ranking**: labels each tier `WELL_UTILIZED` (≥60%), `UNDER_UTILIZED` (15–60%), or `IDLE` (<15%).

### 2. Node Pools, Fair-Share Borrowing & Pre-Pull VRAM Sizing
Rigid per-host limits waste hardware when one team is quiet. **Node Pools** (`/nodes?tab=pools`) group equivalent machines (`pool-gpu-premium`, `pool-gpu-entry`, `pool-cpu`) with three elastic controls per tier:
- **`deserved_slots`**: guaranteed concurrency slots reserved for that tier.
- **`limit_slots`**: ceiling a tier can **borrow** when idle slots exist (*over-quota borrowing*).
- **`over_quota_weight`**: relative priority when competing for borrowed capacity.

When `enable_over_quota_borrowing` is active and a tier becomes **`STARVED`** (`pending_requests > 0` while `allocated_slots < deserved_slots`) while another tier is **`BORROWING`**, Sarrera's QoS queue automatically sorts the starved tier ahead to **reclaim slots** cleanly as active inferences finish.

Before pulling a new 32B or 70B model, the built-in **VRAM Sizing Calculator** (`/nodes?tab=sizing`) estimates **weights + KV Cache + CUDA overhead** (supporting `FP16`, `Q8_0`, `Q6_K`, `Q5_K_M`, `Q4_K_M`, and MoE syntax like `8x7b`):

```bash
curl -sk -X POST https://sarrera.local/admin/discovery/models/size-estimate \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"model_name":"llama3.3:70b","quantization":"Q4_K_M","context_length":8192,"kv_cache_dtype":"fp16"}'
```

Each pool and discovered host gets an instant verdict: `FITS_PURE_VRAM`, `PARTIAL_CPU_OFFLOAD`, `INSUFFICIENT_VRAM`, or `CPU_ONLY`.

### 3. 3-Layer Governance Policies (`Rules / Defaults / Imposed Assets`)
Instead of scattering ad-hoc guardrails across client configs, Sarrera now evaluates **three distinct policy layers** across `global → group:<id> → tier:<id> → user:<id>`:

1. **Rules** *(hard constraints — strictest wins)*: `max_tokens_cap`, `max_temperature`, `max_agent_steps`, union of `forbidden_models`, intersection of `allowed_pools`.
2. **Defaults** *(modifiable — most-specific wins)*: `default_model`, `default_temperature`, `default_max_tokens`.
3. **Imposed Assets** *(injected automatically)*: `imposed_system_prompt`, union of `imposed_mcp_connectors`, and strictest `imposed_dlp_preset`.

Because enforcement runs inside `ai-discovery` on `/v1/chat/completions` (and optionally in `ai-agents`), policies apply uniformly across **Open WebUI, VS Code (Continue/Cline/Roo), cURL, and autonomous agents**—and include a live **Dry-Run Policy Evaluator** in the UI.

### 4. Machine-to-Machine Service Accounts (No TOTP Friction)
Human users should have **TOTP MFA** and AD/LDAP SSO. CI/CD pipelines, monitoring scripts, and MCP servers should not.

**Service Accounts** (`/users?tab=service_accounts`) solve this cleanly:
- Tokens use the `sarrera_sa_` prefix and are stored **only as SHA-256 hashes** on disk (`hmac.compare_digest` verification).
- Plaintext secrets are displayed **once** on creation or rotation—alongside a ready-to-paste MCP JSON snippet.
- Role presets (`readonly`, `operator`, `admin`) map to explicit scopes (`read:cluster`, `read:quotas`, `read:telemetry`, `read:reports`, `mcp:read`, `write:*`).
- Accepted directly by Caddy's `forward_auth` (`/auth/verify`).

### 5. Multi-Channel Notifications & Global System Banners
Operators shouldn't have to stare at dashboards to spot problems. Under **Settings → Notifications & Banners** (`/settings?tab=notifications`):
- **SMTP Email** with non-destructive **Verify Connection** (`EHLO`, optional `STARTTLS`/login, `NOOP`, optional recipient check—never sends real email, never exposes stored passwords).
- **Slack & Generic JSON Webhooks** with strict **SSRF protection** (blocks non-`http`/`https` schemes and cloud metadata IPs like `169.254.169.254`) and one-click **Test**.
- **Global System Banners**: broadcast maintenance notices (`info`, `warning`, `critical`) across both the Admin Console and Developer Workspace with expiration and *"No mostrar"* dismissal.
- Automatic debounced alerts from `ai-discovery` (`dlp_block`, `policy_violation`) and `ai-agents` (`agent_approval_pending`).

### 6. Asynchronous CSV Reports (Analytics)
For executive visibility and European regulatory audits (NIS2, DORA, ENS ALTA, RGPD), **Users → CSV Reports** generates downloadable UTF-8 CSV exports with full lifecycle tracking (`pending → processing → ready | failed`) and bulk delete:
- `token_consumption` (segmented by `group` or `user`)
- `efficiency_utilization` (idle VRAM models + tier ranking)
- `quota_fairness` (`Deserved` vs `Allocated` vs `Limit` matrix)
- `compliance_siem` (tamper-evident SHA-256 hash-chained events)

### 7. Read-Only `sarrera-mcp-server` & 4 SRE Agent Skills
This might be the single most differentiating idea we adapted from Run:ai: **shipping an MCP server plus curated SRE runbooks so AI assistants can triage your cluster safely**.

```json
{
  "mcpServers": {
    "sarrera": {
      "command": "python3",
      "args": ["services/mcp/server.py", "--transport", "stdio"],
      "env": {
        "SARRERA_BASE_URL": "https://sarrera.local",
        "SARRERA_API_TOKEN": "<your-readonly-service-account-token>"
      }
    }
  }
}
```

Key security defaults:
- **Read-only by default**: `--allow-write-tools=false` (`12` read-only tools exposed; `3` write tools hidden and rejected unless opted in).
- **Env-only secrets** for `stdio` transport; `forward_auth`-protected HTTP endpoint at `/admin/mcp`.
- **Non-root container**: `cloudresources/sarrera-mcp:1.16.1` running as `USER sarrera`.
- **4 `agentskills.io` SRE Skills** under `skills/`:
  - `sarrera-cluster-health-summary` — `HEALTHY / DEGRADED / STUCK` verdict per pool.
  - `sarrera-audit-quota-fairness` — `STARVED + BORROWING` pairs and reclaimable slots.
  - `sarrera-vram-utilization-overview` — idle VRAM waste, P95 wait times, efficiency ranking.
  - `sarrera-diagnose-failed-request` — pinpoints whether a failure came from 3-Layer Policies, DLP Guardrails, QoS saturation, or offline nodes.

---

## 🔧 Real-World Lesson from Our Live Cluster (`v1.16.1`)

When we deployed `v1.16.0` to our local 3-node Multipass cluster (`sarrera-node-1`, `sarrera-node-2`, `sarrera-node-3`), our own new analyzer caught three real issues within 60 seconds:

1. **A 5.1s DNS hang on `/admin/discovery/hosts`**: when probing the manager node, `discovery` tried to resolve the optional Docker alias `ai-ollama-local` (inactive when `--profile local-ollama` is off), stalling serially for 5s and causing `BrokenPipeError` disconnects. Adding a cached DNS resolvability check (`_can_resolve_host`), 0.45s TCP pre-checks, single-flight inventory caching, and `ThreadPoolExecutor` parallel probing dropped warm `/hosts` latency from **5,139 ms → 4.2 ms**.
2. **False `STUCK` verdict on non-Ollama control planes**: `sarrera-node-1` (`role: "control-plane"`) fell into `pool-gpu-premium` and flagged it as `nodes_offline`. Teaching `resolve_host_pool()` to separate unassigned control-plane hubs (shown in their own UI strip) instantly surfaced the true cluster state: **`VERDICT: HEALTHY` · `BLOCKER: none`**.
3. **Live host visibility inside Node Pools**: enriching `GET /pools` with `resolved_hosts`, `available_hosts`, and `unassigned_hosts` gave every pool card real-time host status chips plus a 1-click `FilterChip` host selector in the editor.

---

## ⚡ Try It Today

All 5 multi-arch images (`linux/amd64,linux/arm64`) are published on Docker Hub under `cloudresources/sarrera-{auth,discovery,agents,mcp,portal}:1.16.1`:

- **GitHub Repository**: [https://github.com/Sarrera/sarrera](https://github.com/Sarrera/sarrera)
- **Architecture Spec (`SPEC-005`)**: [spec/SPEC-control-plane-ops.md](https://github.com/Sarrera/sarrera/blob/main/spec/SPEC-control-plane-ops.md)
- **Control Plane Ops Guide**: [docs/operations/control-plane-ops.md](https://github.com/Sarrera/sarrera/blob/main/docs/operations/control-plane-ops.md)
- **Node Pools & VRAM Sizing**: [docs/infrastructure/node-pools-and-sizing.md](https://github.com/Sarrera/sarrera/blob/main/docs/infrastructure/node-pools-and-sizing.md)
- **3-Layer Policies & Service Accounts**: [docs/governance-rbac/policies-and-service-accounts.md](https://github.com/Sarrera/sarrera/blob/main/docs/governance-rbac/policies-and-service-accounts.md)
- **MCP Server & SRE Skills**: [docs/clients/mcp-server-and-skills.md](https://github.com/Sarrera/sarrera/blob/main/docs/clients/mcp-server-and-skills.md)

If you're running shared local LLMs without Kubernetes, what operational headache hurts you most today—idle VRAM, unfair team contention, policy enforcement, or troubleshooting blocked requests? Let's compare notes in the comments!
