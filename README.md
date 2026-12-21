<p align="center">
  <img src="assets/cover-devto.jpg" alt="Sarrera AI Inference Gateway" width="100%" style="border-radius: 8px;" />
</p>

<p align="center">
  <img src="assets/sarrera-icon.svg" width="90" height="90" alt="Sarrera Logo" />
</p>

<h1 align="center">Sarrera</h1>

<p align="center">
  <b>Enterprise Local AI Inference Gateway, Access Control (RBAC), Token Quotas, and Heterogeneous GPU/CPU Orchestration.</b>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Orchestration-Docker%20Compose-2496ED?logo=docker" alt="Docker Compose" />
  <img src="https://img.shields.io/badge/Gateway-LiteLLM%20Proxy-4B32C3" alt="LiteLLM" />
  <img src="https://img.shields.io/badge/Observability-Langfuse-000000" alt="Langfuse" />
  <img src="https://img.shields.io/badge/Reverse%20Proxy-Caddy%20v2-1F88C0" alt="Caddy" />
  <img src="https://img.shields.io/badge/Web%20UI-Open%20WebUI-10B981" alt="Open WebUI" />
</p>

---

## 🎯 What is Sarrera?

**Sarrera** (*"Entryway / Threshold / Portal"* in Basque) is a comprehensive platform engineered to deploy a private, secure local AI inference hub for enterprise environments and engineering teams.

It centralizes access to Large Language Models (hosted locally on Ollama, vLLM, or TGI), safeguarding underlying hardware from saturation, metering and restricting consumption per user via subscription Tiers, and auditing every interaction in real-time for compliance, governance, and cost observability.

### 🌟 Core Pillars

1. **Universal OpenAI Compatibility**: Serves a standard `/v1/chat/completions` endpoint seamlessly consumable by IDE extensions such as **VS Code (Continue, Cline, Roo Code)** or internal tooling.
2. **Intelligent Heterogeneous Load Balancing**: Dynamically balances inference traffic across servers with high-end GPUs (NVIDIA A100, RTX 4090), mid-range GPUs (RTX 3060/4060), and CPU clusters using weighted `least-busy` routing and fallbacks.
3. **Role-Based Access Control & Billing Tiers (RBAC)**: Segregates users with virtual API keys mapped to teams with strict monthly budgets and permitted model rosters (e.g., `tier-basic` restricted to 7B models vs `tier-premium` granting access to 32B and deep-reasoning models).
4. **Zero-Latency Exhaustive Auditing**: Native, asynchronous integration with **Langfuse** logging complete prompts, completions, exact token counts, latencies (TTFT), and department cost attribution without degrading developer response times.
5. **Collaborative Web Portal**: **Open WebUI** providing chat, agent management, local authentication, and optional integration with **Active Directory / LDAP**.
6. **Perimeter Security & Networking**: Hardened reverse proxy via **Caddy** with automated TLS/mTLS, hiding internal container networks and unifying routing endpoints.
7. **Hardware Telemetry & Node Operations** *(v1.3.0+)*: **Prometheus** with dynamic service discovery shows live CPU, RAM, disk and GPU usage per compute node, plus drain/reboot/terminal runbooks.
8. **Identity Hardening, Multi-AD/LDAP & 100% Token Governance** *(v1.4.0+)*: Unified `ai-auth` perimeter microservice supporting multiple **Active Directory / OpenLDAP** directories, Username/Password + Google Authenticator **TOTP MFA**, simultaneous Virtual API Key login, and 100% token-based quotas (zero currency) with **Langfuse** token consumption leaderboards per company, group, and user.
9. **Host & Ollama Model Inventory Manager & Access Matrix** *(v1.5.0+)*: Full per-host model inspection (`/api/tags`, `/api/ps`, `/api/version`), remote model pull/delete per physical machine, 1-click route publishing to LiteLLM, and granular `allowed_models` / `allowed_nodes` permissions per Client Group and per User.
10. **Universal Perimeter Auth, Single Sign-On (SSO) & Per-Portal RBAC** *(v1.6.0+)*: Mandatory `forward_auth` across all 7 platform portals (`chat`, `langfuse`, `litellm`, `ollama`, `minio`, `prometheus`, `discovery`), cross-subdomain Single Sign-On (`/auth/sso?portal=<id>` -> `/__sarrera_sso`) with automatic session handshakes for Open WebUI, Langfuse v2, MinIO Console, and LiteLLM UI, and one-by-one `allowed_portals` RBAC checkboxes per Group and per User.
11. **Real-Time Capacity, Priority Queue & QoS Saturation Engine** *(v1.7.0+)*: Multi-threaded inference slot gatekeeper per compute node and subscription tier (`Premium > Standard > Basic`) with 4 selectable saturation policies (`queue_notify` SSE live queue updates, `overflow_fallback`, `queue_silent`, `fast_reject_429`) and a live burst simulator.
12. **EU Regulatory Compliance & SHA-256 SIEM Governance** *(v1.8.0+)*: Technical enforcement and live auditing for **NIS2**, **DORA**, **CRA** (CycloneDX 1.5 SBOM), **RGPD Art. 32 & 33**, **EUCS**, **ISO 27001**, and **ENS ALTA**, with tamper-evident SHA-256 hash-chained **SIEM `CEF:0`** logging, 24h/72h NIS2 incident workflows, and encrypted 3-2-1 backups (`scripts/backup-drp.sh`).
13. **Pre-Inference Guardrails & Prompt DLP Engine** *(v1.9.0+)*: Zero-bypass pre-inference DLP & LLM security gatekeeper covering IDEs and Open WebUI with **23 built-in detectors** (Spanish DNI/NIE/CIF/NSS, IBAN MOD-97, Luhn cards, cloud/code secrets, **Cloudflare Zero Trust DLP Predefined Profiles**, and **Cloudflare AI Gateway Guardrails `P1` + `S1–S14`**), strict **Global Override > User > Group** policy precedence, `block` / `redact` / `audit` enforcement, an interactive **Rule Editor** with 1-click Cloudflare presets, JSON Import/Export, Live DLP Playground, and automatic SIEM SHA-256 reporting.
14. **Smart Model Router** *(v1.10.0+)*: In-process intent classification across **7 categories** (`vision_multimodal`, `tool_calling`, `coding_complex`, `reasoning_math`, `coding_simple`, `long_context`, `general_chat`) with `auto_only` (`sarrera-auto`), `override`, and `load_balance_only` modes, optional local Mini-LLM disambiguation, and live VRAM/slot scoring.
15. **Multi-Theme & 4-Language Portal** *(v1.11.0+)*: Live switching across **5 visual themes** (Dark, Light, System, Midnight Ocean, High Contrast AAA) and **4 languages** (`es`, `en`, `eu`, `ca`).
16. **Sovereign Agent Substrate (`ai-agents`)** *(v1.12.0+)*: Zero-dependency, non-root (`USER sarrera`) durable ReAct runtime with SHA-256 **Effect Journal** (at-most-once replay), `ToolRisk` tiers + **Human-in-the-Loop (`DurableApproval`)** gates, collaborative versioned artifacts (`HTTP 409`), outline-first documents, SSRF-hardened MCP connectors, scheduled tasks, GDPR Art. 17 memory erasure, and OpenAI-compatible `agent/<slug>` endpoints routed 100% through `ai-discovery:8001/v1`.
17. **Node Pools, Fair-Share Borrowing & VRAM Sizing** *(v1.16.0+)*: Logical pools (`pool-gpu-premium`, `pool-gpu-entry`, `pool-cpu`) with `Deserved / Limit / Over-Quota Weight` quotas, `STARVED` vs `BORROWING` reclaim prioritization, idle loaded VRAM detection, P50/P95/P99 queue wait percentiles, per-pool `HEALTHY / DEGRADED / STUCK` verdicts, and a pre-pull Model VRAM Sizing calculator.
18. **3-Layer Governance Policies, Notifications, Banners, CSV Reports & Service Accounts** *(v1.16.0+)*: Cross-interface `Rules / Defaults / Imposed Assets` policies (`global -> group -> tier -> user`), SMTP non-destructive verification, SSRF-hardened Slack/Webhooks, dismissible global System Banners, async UTF-8 CSV Reports (`pending -> processing -> ready/failed`), M2M Service Accounts (`sarrera_sa_` hashed with SHA-256), and a 7-step interactive Guided Tour.
19. **Read-Only MCP Server & Operational SRE Skills** *(v1.16.0+)*: Zero-dependency, non-root `sarrera-mcp-server` (`ai-mcp:8004`, `/admin/mcp*`, `--allow-write-tools=false` by default) with 15 read-only tools (+ 4 opt-in write tools) and 4 `agentskills.io` SRE diagnostic skills under `skills/`.
20. **Zero-K8s AI Workloads, GPU Emulation, AI Workbench & CLI** *(v1.17.0+)*: Run:ai-style `Workspaces` (interactive Lab/Jupyter/VS Code with `/ws/<id>/*` HTTP+WS proxy, pause/resume & idle auto-pause), batch `Training` (Fair-Share quotas & `SIGTERM` preemption), self-service `Inference` (auto-registered in LiteLLM), `EMULATED_GPUS` emulation mode, `worker-agent` (`AF_UNIX` Docker), and stdlib `sarrera` CLI — zero Kubernetes required.

---

## 🏗️ System Topology

```text
                                       [ Clients ]
                       VS Code (Continue/Cline) │ Web UI (Chat & Admin)
                                                │
                                                ▼
                                    ┌───────────────────────┐
                                    │ Reverse Proxy (Caddy) │ :80 / :443 (TLS/mTLS)
                                    │ + ai-auth SSO & RBAC  │ :8002 (forward_auth)
                                    └───────────┬───────────┘
                                                │
                 ┌──────────────────────────────┴──────────────────────────────┐
                 │ Internal Dispatch (RBAC Verified + SSO Headers/Cookies)     │
                 ▼                                                             ▼
     ┌───────────────────────┐                                     ┌───────────────────────┐
     │      open-webui       │ :8080                               │     litellm-proxy     │ :4000
     │  (Chat / SSO Headers) │                                     │ (OpenAI API / RBAC)   │
     └───────────┬───────────┘                                     └───────────┬───────────┘
                 │                                                             │
                 │                                       ┌─────────────────────┼─────────────────────┐
                 │                                       │ (Async Callback)    │                     │
                 │                                       ▼                     ▼                     ▼
                 │                           ┌───────────────────────┐   [GPU Premium]         [GPU Entry/CPU]
                 │                           │   Langfuse Observ.    │  (A100 / RTX 4090)     (RTX 4060 / CPU)
                 │                           │  (Prompts & Metrics)  │    :11434                :11434
                 │                           └───────────┬───────────┘
                 │                                       │
                 └───────────────────┬───────────────────┘
                                     │
                                     ▼
                     ┌───────────────────────────────┐
                     │         ai-backend net        │
                     │  PostgreSQL (5432)            │
                     │  MinIO S3 (9000/9001)         │
                     └───────────────────────────────┘
```

---

## 📁 Repository Structure

```text
sarrera/
├── .antigravity/
│   └── context.md                        # Autonomous execution context for Antigravity
├── assets/
│   ├── sarrera-icon.svg                  # Official Sarrera vector logo
│   └── sarrera-icon.png                  # Rendered PNG icon with transparency
├── config/
│   ├── Caddyfile                         # Reverse proxy routing, forward_auth, SSO & TLS
│   ├── litellm-config.yaml               # Upstream models, weighted routing & Langfuse callbacks
│   ├── prometheus.yml                    # Prometheus config with dynamic HTTP service discovery
│   ├── init-dbs.sql                      # Multi-database PostgreSQL bootstrap script
│   └── vscode-continue-config.sample.json# Sample configuration for VS Code Continue
├── services/
│   ├── agents/
│   │   ├── app.py                        # Sovereign Agent Substrate HTTP/SSE & OpenAI /v1/models wrapper
│   │   ├── substrate_engine.py           # Durable ReAct Engine, Effect Journal, HITL Approvals & Artifacts
│   │   └── test_agents.py                # Unit & integration tests for substrate workflows
│   ├── auth/
│   │   ├── app.py                        # Perimeter Auth, TOTP MFA, Multi-LDAP, RBAC & SSO Bridge
│   │   └── ops_engine.py                 # Service Accounts, SMTP/Webhooks, Banners & Async CSV Reports
│   ├── discovery/
│   │   ├── app.py                        # Dynamic Prometheus HTTP SD, QoS Gatekeeper & Host/Model Inventory
│   │   ├── guardrails_engine.py          # Pre-Inference Guardrails & Prompt DLP Engine (Cloudflare + Spain/EU)
│   │   ├── pools_analytics_engine.py     # Node Pools, Fair-Share Borrowing, Idle VRAM, P95 & Sizing
│   │   ├── policy_engine.py              # 3-Layer Governance Policies (Rules / Defaults / Imposed Assets)
│   │   ├── router_engine.py              # Smart Model Router (Hybrid Intent Classifier & VRAM Scoring)
│   │   └── test_guardrails.py            # Unit tests for checksums, precedence & Cloudflare DLP rules
│   └── mcp/
│       ├── server.py                     # sarrera-mcp-server (stdio + HTTP, read-only by default)
│       ├── Dockerfile                    # Non-root USER sarrera MCP container
│       └── test_mcp_server.py            # MCP JSON-RPC & transport unit tests
├── skills/                               # 4 agentskills.io SRE read-only diagnostic skills
├── examples/
│   └── agent_substrate_quickstart.py     # Runnable E2E Agent Substrate walkthrough (--local or live)
├── frontend/                             # Flutter Web Governance & Telemetry Portal
├── scripts/
│   ├── bootstrap-tiers.sh                # CLI script to initialize tiers in LiteLLM
│   ├── build-portal.sh                   # Compiles and deploys Flutter Web portal
│   ├── bump-version.sh                   # Synchronizes SemVer across all manifests & docs snapshots
│   ├── deploy-multipass.sh               # Multi-node Multipass cluster orchestrator
│   ├── issue-key.sh                      # CLI script to issue user virtual API keys by tier
│   └── smoke-test.sh                     # E2E health check and RBAC isolation tests
├── spec/
│   ├── SPEC-architecture.md              # SPEC-001: Architecture & network topology
│   ├── SPEC-infra.md                     # SPEC-002: Compute nodes & balancing policies
│   ├── SPEC-governance-rbac.md           # SPEC-003: Governance, tiers & audit pipeline
│   └── tasks.md                          # Antigravity task execution plan
├── CHANGELOG.md                          # Official SemVer release history
├── docker-compose.yml                    # Multi-container orchestration stack
├── .env.example                          # Environment variables and secrets template
├── .gitignore                            # Git exclusion rules
└── README.md                             # Main documentation
```

---

## 🚀 Quickstart Guide

### 1. Prerequisites
- Docker Engine 24.0+ and Docker Compose v2.20+.
- Inference backend hosts (servers running Ollama, vLLM, or TGI) reachable over the network.

### 2. Configure Environment Variables
Copy `.env.example` to `.env` and configure your credentials and upstream node endpoints:
```bash
cp .env.example .env
# Edit passwords, Langfuse secrets, and GPU upstream endpoints in .env
```

### 3. Launch Services
Spin up the complete platform in detached mode:
```bash
docker compose up -d
```

Verify the health of the running containers:
```bash
docker compose ps
```

### 4. Initialize Service Tiers
Provision the base teams (`tier-basic` and `tier-premium`) with their respective budgets and rate limits in LiteLLM:
```bash
./scripts/bootstrap-tiers.sh
```

### 5. Issue Virtual API Keys for Developers
Generate a scoped virtual API key for a developer bound to their assigned tier:
```bash
# For Basic Tier (7B models, 15 EUR/month limit):
./scripts/issue-key.sh dev_user tier-basic 90d "Frontend"

# For Premium Tier (32B + R1 reasoning models, 100 EUR/month limit):
./scripts/issue-key.sh dev_senior tier-premium 90d "Core"
```

The script prints the ready-to-use JSON block to paste into the developer's `~/.continue/config.json` for VS Code.

### 6. Run Smoke Tests & Validation
Verify internal connectivity, service health, and RBAC isolation:
```bash
./scripts/smoke-test.sh
```

---

---

## 📚 Complete Documentation Portal (GitHub Pages)

The complete enterprise operations manual, API reference, governance guides, and client setup tutorials are available in the [`docs/`](docs/index.md) directory, pre-configured for **GitHub Pages**:

- [📖 Documentation Portal Home](docs/index.md)
- [🚀 Quickstart Guide](docs/getting-started/quickstart.md)
- [🏗️ System Architecture](docs/getting-started/architecture.md)
- [🛡️ Subscription Tiers & Quotas](docs/governance-rbac/tiers-and-quotas.md)
- [🤖 Sovereign Agent Substrate](docs/governance-rbac/agent-substrate.md) *(v1.12.0+)*
- [🧭 Smart Model Router](docs/governance-rbac/smart-model-router.md) *(v1.10.0+)*
- [🧱 Guardrails & Prompt DLP](docs/governance-rbac/guardrails-dlp.md) *(v1.9.0+)*
- [📜 3-Layer Policies & Service Accounts](docs/governance-rbac/policies-and-service-accounts.md) *(v1.16.0+)*
- [🧩 Node Pools & VRAM Sizing](docs/infrastructure/node-pools-and-sizing.md) *(v1.16.0+)*
- [🧪 AI Workloads & Workbench (Zero-K8s)](docs/infrastructure/workloads-workbench.md) *(v1.17.0+)*
- [📣 Control Plane Ops, Alerts & Reports](docs/operations/control-plane-ops.md) *(v1.16.0+)*
- [🔌 MCP Server & SRE Skills](docs/clients/mcp-server-and-skills.md) *(v1.16.0+)*
- [🧭 Run:ai (K8s) to Sarrera User Manual](docs/clients/runai-k8s-to-sarrera-guide.md) *(v1.17.0+)* · [🎬 YouTube](https://youtu.be/t3uKZRtHU9U) · [MP4](assets/videos/sarrera-v1.17-runai-zero-k8s-guide.mp4)
- [📊 Langfuse Observability & Telemetry](docs/observability/langfuse.md)
- [📈 Prometheus Hardware Telemetry](docs/observability/prometheus-telemetry.md) *(v1.3.0+)*
- [🔐 Multi-Factor Authentication](docs/governance-rbac/mfa.md) *(v1.3.0+)*
- [🏷️ Versioning Policy](docs/operations/versioning.md)
- [💻 VS Code Continue Integration](docs/clients/vscode-continue.md)
- [🛠️ CLI Scripts Reference](docs/operations/scripts-reference.md)
- [🔧 Troubleshooting Guide](docs/operations/troubleshooting.md)

### Publishing to GitHub Pages
1. Push your repository to GitHub: `git push origin main`.
2. Go to **Settings** -> **Pages** in your GitHub repository.
3. Under **Build and deployment**, select **GitHub Actions** (the automated workflow in [`.github/workflows/deploy-docs.yml`](.github/workflows/deploy-docs.yml) will build and publish the site automatically) OR choose **Deploy from a branch** and select `/docs`.
4. To preview locally with Docsify:
   ```bash
   python3 -m http.server 8000 --directory docs
   # Open http://localhost:8000 in your browser
   ```

---

## 📖 Detailed Technical Specifications

For formal design documents crafted for Google Antigravity:
- [SPEC-001: General Architecture and Network Topology](spec/SPEC-architecture.md)
- [SPEC-002: Infrastructure and Inference Nodes](spec/SPEC-infra.md)
- [SPEC-003: Governance, Tiers, and Auditing](spec/SPEC-governance-rbac.md)
- [SPEC-004: Sovereign Agent Substrate](spec/SPEC-agent-substrate.md)
- [SPEC-005: Control Plane Ops, Pools, 3-Layer Policies & MCP Server](spec/SPEC-control-plane-ops.md)
- [Task Execution Plan](spec/tasks.md)

