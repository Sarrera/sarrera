# Sarrera Platform - Release History & Changelog

This document mirrors the official [Sarrera Documentation Changelog](docs/operations/changelog.md).

---

## [v1.17.0] — 2026-12-21

### 🚀 Enhancements & New Features (MINOR)
* **Zero-K8s Run:ai-Style AI Workloads Engine, GPU Emulation, AI Workbench & CLI (`v1.17.0`)** — [SPEC-006](spec/SPEC-workloads-engine.md) · [Workloads & Workbench](docs/infrastructure/workloads-workbench.md):
  * **Worker Node Agent with GPU Emulation (`services/worker-agent/`, port `8006`)**: Zero-dependency Docker `AF_UNIX` executor (never exposes `/var/run/docker.sock` over TCP), authenticated via `WORKER_AGENT_TOKEN` (`hmac.compare_digest`), enforcing `no-new-privileges`, `cap-drop=ALL`, `PidsLimit=512`, CPU/RAM limits, and isolated `sarrera-user-workloads` network. Supports real `nvidia-smi` telemetry AND first-class `EMULATED_GPUS` (`<count>x<model>:<vram_gb>GB:<mps|exclusive|mig>`) with live container-label VRAM/fraction accounting.
  * **Workloads Control Plane, Fair-Share Scheduler & WS Proxy (`services/workloads/`, port `8005`, non-root `USER sarrera`)**: SQLite WAL state for `Projects` (`Deserved / Limit / Over-Quota Weight`), `Environments` (built-in fast Python Lab, JupyterLab, VS Code `code-server`, checkpoint-aware PyTorch Training, fast emulated OpenAI Inference, vLLM), `Compute Profiles`, `Data Sources` (Volume/MinIO/Git), and 1-click `Templates`. Fair-Share scheduler with fractional GPU bin-packing, preemption (`SIGTERM` checkpoint grace for borrowing `training` jobs), idle auto-pause for `workspace`s, automatic LiteLLM Gateway registration for `inference` endpoints, SIEM SHA-256 audit emission, and pure-stdlib HTTP/WebSocket proxy at `/ws/<id>/*`.
  * **Cross-Service Integrations**: Added `workloads` portal to `ai-auth` RBAC/SSO + internal `POST /auth/security/audit/internal` SIEM endpoint, workload governance fields in `policy_engine.py`, 3 read-only + 1 opt-in write MCP tools in `sarrera-mcp-server`, Caddy `/admin/workloads/*` + `/ws/*` + `workloads.<domain>` routes, and Docker Compose Hub/Worker definitions.
  * **AI Workbench & Admin Workloads UI (`frontend/lib/features/workloads/`)**: Embedded `WorkbenchSection` inside `DeveloperPortalView` for end-users plus full 4-tab admin `WorkloadsView` (`/workloads`) with 4-language i18n (`es / en / eu / ca`).
  * **Run:ai-Style CLI (`cli/sarrera_cli.py`)**: Zero-dependency Python CLI supporting `login`, `status`, `gpu status`, `project list`, `template list`, and `workspace | training | inference submit/list/pause/resume/stop/logs/delete/open`.

---

## [v1.16.1] — 2026-12-19

### 🐛 Bug Fixes & Performance (PATCH)
* **Sub-100ms Parallel Host Discovery, Live Hosts in Node Pools & Accurate Cluster Health (`services/discovery/app.py`, `pools_analytics_engine.py`, `NodeRepository`, `NodePoolsTab`)**:
  * **Eliminated 5.1s DNS Hang & `BrokenPipeError`**: Added cached DNS resolvability check (`_can_resolve_host`) and fast TCP pre-checks (`_url_port_open`, 0.45s) before probing optional Docker aliases (`ai-ollama-local` / `ai-magnitude-local`), parallelized host probes with `ThreadPoolExecutor`, added single-flight locking on cold `/hosts` cache misses, used cached inventory on `GET /hosts` (with `?refresh=1` opt-in), and handled client disconnects cleanly.
  * **Accurate Pool Classification & Non-Oversubscribed Defaults**: Fixed `DEFAULT_POOLS` so `gpu-worker` (`sarrera-node-2`) maps to `pool-gpu-premium`, excluded unreachable `control-plane` hubs (`sarrera-node-1`) from falsely triggering `STUCK: nodes_offline` in `/analytics/cluster-health`, and balanced default `deserved_slots` so healthy 2-slot nodes report `HEALTHY`.
  * **Live Discovered Hosts in `NodePoolsTab` & Resilient `NodeRepository`**: Enriched `GET /pools` with `resolved_hosts`, `available_hosts`, and `unassigned_hosts`, displayed live host chips inside each Node Pool card + unassigned control-plane strip + clickable `FilterChip` host picker in the pool editor, and added 1-retry error surfacing in `NodeRepository.getHostsInventory()`.
  * **Resilient Multi-Node Deploy Script (`scripts/deploy-multipass.sh`)**: Scoped remote `docker compose pull` to Sarrera's own services (`auth discovery agents mcp caddy`) with `--no-build` so external third-party registry hiccups never interrupt cluster rollouts.

---

## [v1.16.0] — 2026-12-19

### 🚀 Enhancements & New Features (MINOR)
* **Run:ai-Inspired Control Plane Operations, Node Pools, 3-Layer Policies, Async Reports, Notifications, Service Accounts, MCP Server & SRE Skills (`v1.16.0`)** — [SPEC-005](spec/SPEC-control-plane-ops.md) · [Control Plane Ops](docs/operations/control-plane-ops.md) · [Node Pools & Sizing](docs/infrastructure/node-pools-and-sizing.md) · [Policies & Service Accounts](docs/governance-rbac/policies-and-service-accounts.md) · [MCP & SRE Skills](docs/clients/mcp-server-and-skills.md):
  * **Real Efficiency, Idle VRAM & Cluster Health Verdicts (`services/discovery/pools_analytics_engine.py`, `DashboardView`, `CapacityView`)**: Added global filter bar (`time_range`, `pool`, `tier`), per-pool `HEALTHY / DEGRADED / STUCK` verdicts (distinguishing `pool_saturated` from `scheduler_stuck` and `nodes_offline`), idle loaded VRAM detection (`idle_vram_gb` / `vram_waste_percent`), `P50 / P95 / P99` queue wait-time percentiles + histogram buckets, and tier efficiency ranking (`WELL_UTILIZED / UNDER_UTILIZED / IDLE`).
  * **Node Pools, Fair-Share Borrowing & Model VRAM Sizing (`NodesView`, `/pools*`, `/analytics/quota-fairness`, `/models/size-estimate`)**: Logical Node Pools (`pool-gpu-premium`, `pool-gpu-entry`, `pool-cpu`) with `deserved_slots`, `limit_slots`, `over_quota_weight`, `STARVED` vs `BORROWING` reclaim prioritization in QoS queue sorting, over-subscription alerts, and a pre-pull VRAM sizing & compatibility calculator (`FITS_PURE_VRAM`, `PARTIAL_CPU_OFFLOAD`, `INSUFFICIENT_VRAM`, `CPU_ONLY`).
  * **3-Layer Governance Policies (`services/discovery/policy_engine.py`, `/policies*`, `GuardrailsView`)**: Cross-interface enforcement (`global -> group -> tier -> user`) separating hard **Rules** (`max_tokens_cap`, `max_temperature`, `forbidden_models`, `allowed_pools`, `max_agent_steps`), modifiable **Defaults**, and mandatory **Imposed Assets** (`imposed_system_prompt`, `imposed_mcp_connectors`, `imposed_dlp_preset`), with dry-run evaluator and optional `DISCOVERY_HOST` hook in `ai-agents`.
  * **Multi-Channel Notifications & System Banners (`services/auth/ops_engine.py`, `SettingsView`, `SystemBannersBar`)**: SMTP config with non-destructive **Verify** (masked password), SSRF-hardened Slack/JSON Webhooks with **Test** & delivery log, internal debounced dispatch from `ai-discovery` and `ai-agents` (`agent_approval_pending`, `dlp_block`, `policy_violation`), and dismissible global UI banners visible in both Admin Console and Developer Workspace.
  * **Async CSV Reports & M2M Service Accounts (`UsersView`, `/auth/reports*`, `/auth/service-accounts*`)**: Background UTF-8 CSV exports (`token_consumption`, `efficiency_utilization`, `quota_fairness`, `compliance_siem`) with lifecycle tracking and bulk delete; Service Accounts (`sarrera_sa_` tokens stored as SHA-256 hashes, 1-time secret modal, rotate, scopes, no TOTP MFA) accepted by `/auth/verify` and `Caddy`.
  * **Read-Only `sarrera-mcp-server` & 4 SRE Agent Skills (`services/mcp/`, `skills/`, `docker-compose.yml`, `config/Caddyfile`)**: Zero-dependency non-root (`USER sarrera`) MCP server (`stdio` + `http :8004`, `/admin/mcp*` guarded by `forward_auth`, `--allow-write-tools=false` default) exposing 12 read-only tools (+ 3 opt-in write tools), CycloneDX 1.5 SBOM registration, and 4 `agentskills.io` SRE skills (`sarrera-cluster-health-summary`, `sarrera-audit-quota-fairness`, `sarrera-vram-utilization-overview`, `sarrera-diagnose-failed-request`).
  * **Guided Tour & 4-Language i18n (`GuidedTourDialog`, `app_localizations.dart`)**: Added 7-step interactive walkthrough trigger in top bar & Settings, collapsible sidebar submenus for new tabs, and full `es / en / eu / ca` localization.

---

## [v1.15.0] — 2026-12-17

### ⚡ Enhancements & New Features (MINOR)
* **Native Magnitude Inference Backend Integration (`services/discovery/app.py`, `docker-compose.yml`, `NodesView`)** — [docs](docs/infrastructure/inference-nodes.md):
  * **Multi-Engine Discovery & Probing (`probe_magnitude_node`, `probe_inference_node`, `detect_node_engine`)**: Added native support for [Magnitude](https://github.com/magnitudedev/magnitude) (`magnitudedev/magnitude`, Apache-2.0, non-root `UID 1000`, `:10100/inference/v1`) alongside Ollama (`:11434`). Probes `/inference/v1/models`, reports tiered `GPU+RAM+NVMe` & `shared_prefix_cache` capabilities, strips both `ollama/` and `openai/` prefixes during Smart Router & QoS host matching, persists custom hosts under `/data` when writable, and returns helpful CLI/Web UI guidance on `/hosts/pull` & `/hosts/delete-model`.
  * **Docker Compose Profile & LiteLLM Routing (`docker-compose.yml`, `config/litellm-config.yaml`)**: Added optional `--profile local-magnitude` (`ai-magnitude-local` on `:10100` with `magnitude_data:/data`) and `MAGNITUDE_HOST` propagation into `litellm` and `discovery` (`GET /targets/all` `env_map`).
  * **Compute Nodes Portal Support (`HostModel`, `NodeRepository`, `NodesView`)**: Added engine selector (`Ollama (:11434)` vs `Magnitude (:10100)`), `MAGNITUDE · GPU+RAM+NVMe` badges, Management dialog (`docker exec ai-magnitude-local magnitude pull <model>`), and automatic `openai/` + `api_key` LiteLLM route publishing.

---

## [v1.14.0] — 2026-12-17

### 🚀 Enhancements & New Features (MINOR)
* **Agent Substrate Durable Runtime & KV-Cache Sticky Routing (`v1.14.0`)** — [docs](docs/governance-rbac/agent-substrate.md) · [SPEC-004](spec/SPEC-agent-substrate.md):
  * **Append-Only Event Log (`run_events`, `GET /runs/<id>/events`)**: Records sequential per-run lifecycle events (`run_started`, `context_compacted`, `tool_executed`, `blob_offloaded`, `subagent_delegated`, `approval_paused`, `approval_decided`, `budget_ceiling_reached`, `run_completed`) in SQLite WAL and SSE streams.
  * **Deterministic Sliding-Window Context Compaction (`compact_messages`)**: Automatically summarizes intermediate turns exceeding `context_compaction_chars` while preserving the system prompt, initial request, and recent turns.
  * **Data-by-Reference Tool Chaining (`tool_blobs`, `blob_inspect`, `GET /blobs/<id>`, `sandbox_runner.py`)**: Oversized tool outputs (`> max_inline_result_bytes`) offload out-of-band with lightweight `handle://blob_...` references and can be injected directly as `DATA` into the isolated `python -I` sandbox (`code_sandbox_eval(input_handles=[...])`).
  * **Hierarchical Supervisor Swarms & Sub-Budgets (`sarrera-supervisor`, `delegate_subagent`)**: Seeded the 4th specialist agent supporting bounded parent-to-child delegation (`depth <= 2`, anti-self-delegation, capped remaining steps/tokens/USD cost) surfaced in `AgentsView`.
  * **USD Spend Ceilings & Egress Domain Allowlist (`max_cost_usd`, `egress_allowed_domains`)**: Tracks `estimated_cost_usd` per run, halts runaway executions cleanly, reveals `auth_mode: keyless_gateway_injected` without leaking secrets, and blocks unauthorized external MCP hostnames (`AGENT_EGRESS_BLOCKED`).
  * **KV-Cache Sticky Session Routing (`services/discovery/router_engine.py`, `X-Sarrera-Session-Id`)**: Preserves model/node affinity across multi-turn agent sessions within `kv_sticky_ttl_sec`, emitting `X-Sarrera-Router-KV-Sticky: hit|miss` and tracking `kv_sticky_hits`.

---

## [v1.13.0] — 2026-12-17

### 🚀 Enhancements & New Features (MINOR)
* **Agent Substrate Pro: Open WebUI `/v1` Streaming, Binary Docs + MinIO, Hybrid RRF Search, Code Sandbox & Read-Only SQL (`v1.13.0`)** — [docs](docs/governance-rbac/agent-substrate.md):
  * **Universal Open WebUI & IDE `/v1` Integration (`services/discovery/app.py`, `services/agents/app.py`)**: `ai-discovery` now automatically merges `agent/<slug>` entries into `GET /v1/models` and delegates `agent/*` `/v1/chat/completions` requests (including standard OpenAI SSE `chat.completion.chunk` streaming) to `ai-agents` *after* Guardrails DLP inspection.
  * **Binary Document Intelligence & MinIO S3 Archival (`services/agents/document_intel.py`, `POST /documents/upload`)**: Zero-dependency extractors for `.pdf` (FlateDecode + `needs_ocr` detection), `.docx`, `.xlsx`, `.pptx`, `.odt`, `.html`, and `.csv`, with pure-stdlib AWS SigV4 archival into MinIO (`sarrera-agents` bucket) and automatic section chunking.
  * **Hybrid Lexical + Vector RRF Search (`POST /documents/search`)**: Combines BM25-style TF-IDF lexical scoring and character 3-gram cosine similarity via Reciprocal Rank Fusion (RRF).
  * **Isolated Python Code Sandbox (`services/agents/sandbox_runner.py`, `code_sandbox_eval`, `POST /sandbox/eval`)**: AST import/builtin allowlist + isolated `python -I` subprocess with `resource.setrlimit` bounds (strictly non-root, no `SYS_ADMIN`).
  * **Governed Read-Only SQL Analytics & Thread Branching (`sql_query_readonly`, `/datasets/*`, `POST /runs/<id>/fork`)**: Import CSV/JSON datasets into `sarrera_analytics.db`, query via `PRAGMA query_only = ON` (capped at 200 rows + SIEM logging), and fork any conversation thread with full message lineage.
  * **Collaborative Workbench Upgrades (`AgentsView`)**: Added Split Editor | Live Preview + 1-click Version Restore on artifacts, Run Thread Forking, Binary PDF/Office upload, Hybrid Search bar, and a Read-Only SQL Console.

---

## [v1.12.1] — 2026-12-16

### 📚 Documentation & Examples (PATCH)
* **Sovereign Agent Substrate Practical Examples & Repository Documentation**:
  * Expanded [docs/governance-rbac/agent-substrate.md](docs/governance-rbac/agent-substrate.md) with 7 step-by-step cURL & Python SDK examples (OpenAI `/v1/chat/completions`, custom agents with budgets, Human-in-the-Loop `DurableApproval` pause/resume + SSE streaming, collaborative artifacts `HTTP 409 Conflict`, outline-first documents, SSRF-hardened MCP connectors, and scheduled tasks + GDPR Art. 17 memory erasure) plus the complete endpoint reference table.
  * Added the runnable end-to-end walkthrough [`examples/agent_substrate_quickstart.py`](examples/agent_substrate_quickstart.py) supporting both zero-infrastructure `--local` verification and live `--base-url` Sarrera clusters.
  * Updated `README.md`, `docs/index.md`, `docs/README.md`, and `spec/SPEC-architecture.md` with `ai-agents` (`v1.12.0+`), `Smart Model Router`, and `SPEC-004`.

---

## [v1.12.0] — 2026-12-16

### 🤖 Enhancements & New Features (MINOR)
* **Sarrera Sovereign Agent Substrate (`services/agents`, `/admin/agents/*`, `agents.<domain>`, `AgentsView`)** — [docs](docs/governance-rbac/agent-substrate.md) · [SPEC-004](spec/SPEC-agent-substrate.md):
  * Introduced a native, zero-dependency **Agent Substrate** microservice (`ai-agents`, port `8003`, SQLite WAL in `agents_data`, non-root `USER sarrera`) delivering durable agent execution while preserving Sarrera's zero-bypass inference, RBAC, and EU compliance perimeter.
  * **Durable ReAct Runtime & SHA-256 Effect Journal**: Deterministic `effect_id` journaling guarantees at-most-once tool execution on replay/resume with per-agent `max_steps`, `max_tool_calls`, and `max_tokens_per_run` budgets.
  * **ToolRisk Governance & Human-in-the-Loop (`DurableApproval`)**: Tools classified as `safe`, `moderate`, or `destructive` (`calculator` AST evaluator, `document_outline`, `document_read_section`, `document_search`, `memory_search`, `memory_save`, `artifact_read`, `artifact_write`, `mcp_http_call`, `change_ticket_exec`) pause automatically at configurable `approval_threshold` gates and resume via `POST /approvals/<id>/decide`.
  * **Collaborative Versioned Artifacts (HTTP 409)**: Optimistic concurrency (`expected_version`) reconciles human edits and agent writes with full `artifact_versions` lineage.
  * **Outline-First Documents, Scheduled Runs & GDPR Art. 17 Memory**: Section-indexed workspace documents, periodic scheduler (`check_due_schedules`), SSRF-hardened MCP/HTTP connector validation, and `POST /memories/erase` with SHA-256 SIEM `CEF:0` audit logging (`AGENT_APPROVAL_REQUESTED`, `AGENT_APPROVAL_DECIDED`, `AGENT_MEMORY_ERASED`, `AGENT_CHANGE_EXECUTED`).
  * **Perimeter Integration & Admin Portal Console (`/agents`)**: Wired Caddy `forward_auth` + `agents` portal RBAC (`allowed_portals`) + CRA CycloneDX 1.5 SBOM entry in `ai-auth`, OpenAI-compatible `/v1/models` & `/v1/chat/completions`, and a 4-section Flutter **Agent Substrate** console (`Agents & Connectors`, `Approvals HITL`, `Runs, Playground & Artifacts`, `Schedules, Docs & GDPR Memory`) with 4-language i18n.

---

## [v1.11.0] — 2026-12-09

### ⚙️ Enhancements & New Features (MINOR)
* **Portal Settings (Gear Icon), Multi-Theme Engine & 4-Language i18n (`AppTheme`, `SarreraI18n`, `SettingsView`, `SettingsDialog`)** — [docs](docs/configuration/portal-preferences.md):
  * Added a **Settings** entry with the gear icon (`⚙️`) across the Admin sidebar & top bar (`/settings`), as well as a quick Settings dialog on the Landing Page, Sign-In screen, and Developer Workspace.
  * **5 Selectable UI Themes** with live instant switching, live preview card, and `localStorage` persistence: **Dark (Sarrera)**, **Light (Enterprise)**, **System (Auto)**, **Midnight Ocean**, and **High Contrast (WCAG AAA)**.
  * **4 Interface Languages**: **Español (`es`)**, **English (`en`)**, **Euskara (`eu`)**, and **Català (`ca`)**, updating navigation, controls, tooltips, landing hero, login screen, and developer workspace immediately.

---

## [v1.10.0] — 2026-12-09

### 🧭 Enhancements & New Features (MINOR)
* **Smart Model Router (`services/discovery/router_engine.py`, `/admin/discovery/router/*`, `SmartRouterView`)** — [docs](docs/governance-rbac/smart-model-router.md):
  * Added an intelligent **Smart Model Router** in the Sarrera inference pipeline (after Guardrails DLP and before QoS slot scheduling) that dynamically selects the best model for each request.
  * **3 Selectable Routing Modes**:
    * **Mode A (`auto_only`)**: Routes requests targeting the virtual model `sarrera-auto` (automatically exposed in `GET /v1/models` for Open WebUI, Continue, Cline, and Roo Code) while preserving explicit model choices.
    * **Mode B (`override`)**: Evaluates and redirects all requests to the optimal model, respecting configurable `bypass_models`.
    * **Mode C (`load_balance_only`)**: Bypasses prompt classification and balances traffic across healthy, least-busy models/nodes with VRAM-warm tie-breaking.
  * **Hybrid Intent Classifier (Heuristic + Optional Local Mini-LLM)**: Sub-millisecond deterministic classification across **7 categories** (`vision_multimodal`, `tool_calling`, `coding_complex`, `reasoning_math`, `coding_simple`, `long_context`, `general_chat`) with optional local Mini-LLM disambiguation via LiteLLM or Ollama when heuristic confidence falls below threshold.
  * **4 Optimization Strategies & RBAC Enforcement**: `balanced`, `quality_first`, `cost_speed`, and `vram_warm`, strictly honoring user `allowed_models`, tier minimums, and real-time node/VRAM telemetry.
  * **Full Client Transparency**: Configurable SSE notification banner, ASCII-safe `X-Sarrera-Router-*` response headers, optional `metadata.sarrera_router` injection for Langfuse, and a 4-tab **Smart Model Router** portal section with a live candidate-scoring simulator and analytics dashboard.

---

## [v1.9.1] — 2026-11-29

### 🧭 UI & Navigation Polish (PATCH)
* **Collapsible Sidebar Submenus with Disclosure Triangles (`AppShell`, `main.dart`)**:
  * Migrated internal dashboard `TabBar` submenus into collapsible secondary options under their parent entries in the left sidebar navigation (`Users & Keys`, `Compute Nodes`, `Guardrails & DLP`, `Security & EU Compliance`).
  * Added animated disclosure triangles (`▶` / `▼`) to expand or collapse each group's sub-options, with automatic expansion when navigating directly to a section.
  * Connected each secondary option to URL query-driven dashboard routes (`/users?tab=*`, `/nodes?tab=*`, `/guardrails?tab=*`, `/certificates?tab=*`) and removed redundant in-page tab bars from `UsersView`, `NodesView`, `GuardrailsView`, and `CertificatesView` for cleaner vertical space.

---

## [v1.9.0] — 2026-11-28

### 🛡️ Enhancements & New Features (MINOR)
* **Pre-Inference Guardrails & Prompt DLP Engine (`services/discovery/guardrails_engine.py`, `/admin/discovery/guardrails/*`, `GuardrailsView`)** — [docs](docs/governance-rbac/guardrails-dlp.md):
  * Implemented a modular, sub-millisecond **Guardrails & Data Loss Prevention (DLP)** engine integrated into the Sarrera Gatekeeper with **23 built-in industry detectors** combining **Cloudflare Zero Trust DLP Predefined Profiles**, **Cloudflare AI Gateway Guardrails (`P1` + `S1–S14`)**, and real mathematical checksums:
    * **Spanish & EU PII / Cloudflare National IDs & Health (RGPD / LOPDGDD / HIPAA / ENS)**: Spanish **DNI/NIF & NIE** (modulo-23), **CIF**, **Social Security Number (NSS)** (mod-97), US SSN, EU/ES passports, **Health/PHI medical records & diagnoses**, emails (allowlist-aware), and phone numbers.
    * **Financial Data / Cloudflare Financial (PCI-DSS / DORA)**: SEPA/Spanish **IBAN** (ISO 7064 MOD-97), credit/debit cards (**Luhn**), and **SWIFT/BIC & ABA routing** codes.
    * **Developer Secrets / Cloudflare Credentials (OWASP LLM02)**: AWS, Azure SAS/Storage, GCP, Cloudflare API tokens, GitHub/GitLab/Slack/Stripe/OpenAI keys, PEM/SSH private keys, JWT/Bearer tokens, and database URIs with embedded passwords.
    * **Cloudflare AI Guardrails (`P1`, `S1–S14`) & Corporate IP (OWASP LLM01 / LLM06 / LLM07)**: Prompt Injection & Jailbreak (`P1`), Code Interpreter Abuse / reverse shells / destructive commands (`S14`), malware/phishing/harmful content (`S1–S11`), specialized regulated advice (`S6`), IP/DRM bypass (`S8`), internal IPv4/domains, confidentiality headers, production SQL data dumps, and max prompt size limits.
  * **Interactive Rule Editor, Cloudflare 1-Click Presets & JSON Import/Export (`POST /admin/discovery/guardrails/preset`)**:
    * Every built-in rule can be adjusted and extended in-place with Cloudflare-style `min_matches` thresholds, additional regexes, extra keywords, per-rule exceptions, custom labels, and custom redaction tags.
    * Full CRUD Custom Rule Editor with live regex/keyword matching preview, **4 one-click Cloudflare/Enterprise Preset Profiles**, and **JSON Import/Export**.
  * **Deterministic Policy Precedence (`Global Override > User > Group`)**:
    * When **Global Policy** is active, it applies universally and overrides all User and Group policies.
    * When **Global Policy** is disabled, Sarrera evaluates individual **User policies** first and falls back to **Group policies** (merging multiple active groups by most-restrictive action: `block > redact > audit`).
  * **3 Enforcement Actions**: **`block`** (immediate HTTP 400 OpenAI-compatible error with zero GPU/token usage), **`redact`** (in-place masking before reaching LiteLLM, Ollama, or Langfuse, with optional stream notice), and **`audit`** (dry-run logging).
  * **Zero-Bypass Coverage**: Routed Open WebUI (`OPENAI_API_BASE_URL=http://discovery:8001/v1`) and `/v1/embeddings` + `/v1/responses` through the Guardrails Gatekeeper alongside IDE `/v1/chat/completions` traffic, persisted policies in a dedicated `discovery_data` Docker volume, and exposed a future-ready `GUARDRAILS_URL` hook for standalone container extraction.
  * **SIEM SHA-256 (`CEF:0`) Integration (`POST /auth/compliance/internal-event`)**: Automatically records DLP blocks, redactions, and audit alerts into Sarrera's tamper-evident SHA-256 SIEM chain using only masked previews (never storing raw PII).
  * **New Admin Portal View (`Guardrails & DLP`, `/guardrails`)**: Four-tab governance console featuring **Global Policy** management, **Group & User Policies** editor with live precedence indicators, **Live DLP Playground** with 1-click realistic test prompts, and **Incident History & KPIs**.

---

## [v1.8.0] — 2026-10-19

### 🛡️ Enhancements & EU Security Compliance (MINOR)
* **EU Regulatory Compliance & Cybersecurity Governance Engine (`/auth/compliance/*`, `CertificatesView`)** — [docs](docs/governance-rbac/eu-security-compliance.md):
  * Implemented technical enforcement and real-time posture auditing (`GET /auth/compliance/status`) for mandatory European frameworks: **Directiva NIS2 (UE 2022/2555)**, **DORA (Reglamento UE 2022/2554)**, **Cyber Resilience Act (CRA — UE 2024/2847)**, **RGPD Art. 32 & 33**, **Esquema EUCS (ENISA Cloud Certification — Nivel Alto)**, **ISO/IEC 27001:2022**, and **Esquema Nacional de Seguridad (ENS RD 311/2022 — Categoría ALTA)**.
  * **Tamper-Evident SHA-256 SIEM Audit Log (`GET /auth/compliance/audit-log`)**: Every authentication, MFA enrollment, RBAC/PAM portal check, and security event is recorded with cryptographic hash-chaining (`prev_hash -> entry_hash`) and exported in standard **SIEM Common Event Format (`CEF:0`)**.
  * **NIS2 Art. 23 (24h/72h) & DORA Art. 19 Incident Reporting Engine (`POST /auth/compliance/incident`)**: Generates immutable forensic incident records with automatic legal SLA deadlines for **24h Early Warning**, **72h CSIRT Notification** (CCN-CERT / INCIBE-CERT / ENISA), and **30-day DORA Final Report**.
  * **CRA CycloneDX 1.5 SBOM Generator (`GET /auth/compliance/sbom`)**: Live Software Bill of Materials inventory with verified Package URLs (`purl`) across all Sarrera services.
  * **Immutable 3-2-1 Backup & Disaster Recovery Automation (`scripts/backup-drp.sh`)**: Atomic PostgreSQL (`litellm`, `langfuse`) and configuration snapshots with `SHA256SUMS` forensic manifest and `AES-256-CBC` (`PBKDF2 100,000 iterations`) encryption at rest.

---

## [v1.7.0] — 2026-10-19

### 🚀 Enhancements & New Features (MINOR)
* **Real-Time Capacity, Priority Queue & QoS Saturation Engine (`/admin/discovery/qos/*`, `/v1/chat/completions`, `CapacityView`)** — [docs](docs/governance-rbac/tiers-and-quotas.md):
  * Implemented a multi-threaded **Sarrera QoS & Priority Queue Gatekeeper** (`services/discovery/app.py` + `Caddyfile`) that tracks maximum concurrent inference slots per physical compute node (`sarrera-node-1`, `sarrera-node-2`, `sarrera-node-3`, and custom hosts) and per subscription tier (`tier-premium`, `tier-standard`, `tier-basic`).
  * Added **4 selectable saturation & queue policies** (configurable globally or per Tier) plus combinable feature switches:
    1. **`queue_notify` (Priority Queue + Live Client SSE Notification)**: Enqueues requests when all nodes are saturated, orders the queue by Tier priority (`Premium [100] > Standard [50] > Basic [10]`), and streams real-time SSE queue position and node assignment updates directly to Open WebUI and IDE clients.
    2. **`overflow_fallback` (Intelligent Node/Model Overflow)**: Automatically redirects requests to a secondary fallback model/node with free slots without waiting when primary nodes reach 100% concurrency.
    3. **`queue_silent` (Silent Priority Queue)**: Holds HTTP connections in priority order without injecting SSE status banners into the stream.
    4. **`fast_reject_429` (Immediate HTTP 429 Rejection)**: Immediately returns `429 Too Many Requests` (`sarrera_capacity_exceeded`) when all concurrent slots are full.
* **Real-Time Capacity & Queues Control Panel (`/capacity` & Overview Banner)**:
  * New **Capacity & Queues** view in the Admin Control Panel with live 2.5s auto-refresh showing global slot utilization, per-machine active/max slots with live `[-]`/`[+]` capacity adjustment, per-tier concurrency and priority rules, live waiting queue table, and a 1-click **Multi-Tier Burst Simulator** (`POST /qos/simulate`).

---

## [v1.6.0] — 2026-10-13

### 🚀 Enhancements & New Features (MINOR)
* **Perimeter Authentication & Single Sign-On (SSO) Across All Platform Portals (`/auth/sso`, `/__sarrera_sso`, `Caddyfile`)** — [docs](docs/governance-rbac/groups-and-tenancy.md):
  * Enforced Caddy `forward_auth auth:8002` across **all 7 platform portals and subdomains** (`chat`, `langfuse`, `litellm`, `ollama`, `minio`, `prometheus`, `discovery`) on both subdomain (`*.localhost`, `*.nip.io`) and subpath (`/chat*`, `/admin/*`) routes—unauthenticated visitors are automatically redirected to `/login` and unauthorized users receive a styled `403 RBAC Access Denied` screen (`/auth/denied`).
  * Implemented unified **Single Sign-On (`/auth/sso?portal=<id>` -> `/__sarrera_sso`)** that transfers the signed `sarrera_session` across subdomains and performs automatic zero-prompt sign-in for **Open WebUI** (via trusted headers `X-User-Email`, `X-User-Name`, `X-User-Role`, `X-User-Groups`), **Langfuse v2** (via headless organization/project initialization + NextAuth `/api/auth/callback/credentials` cookie handshake), **MinIO Console** (via `/api/v1/login` STS session cookie handshake), and **LiteLLM UI** (`/ui`).
* **Granular Per-Portal RBAC for Client Groups & Individual Users (`allowed_portals`)**:
  * Added `allowed_portals` permissions per **Client Group** and per **User** (stored in Authentik attributes and LiteLLM metadata with automatic group-to-user inheritance).
  * Added one-by-one `FilterChip` portal checkboxes (`Open WebUI Chat`, `Langfuse Audit`, `LiteLLM Gateway`, `Ollama Engine`, `MinIO S3 Storage`, `Prometheus Metrics`, `Node Discovery`) in User Configuration, Group Configuration, the Compute Nodes RBAC Matrix tab, and the Developer Workspace SSO Portal Launcher.

---

## [v1.5.1] — 2026-10-13

### 🐛 Bug Fixes & Improvements (PATCH)
* **Global Text Selection & Copy Across All Portal Interfaces (`SelectionArea`)**:
  * Wrapped `AppShell` (Admin Portal sidebar, header, and all views: `Overview`, `Tiers & Quotas`, `Users & Groups`, `Usage & Audit`, `Compute Nodes`, `SSL & Certificates`), `LandingView`, `DeveloperPortalView`, and modal inspection dialogs in Flutter `SelectionArea` widgets so all CanvasKit `Text` elements (IPs, hostnames, model tags, API keys, quotas, and CLI snippets) can be selected with the mouse and copied (`Cmd+C` / `Ctrl+C`).

---

## [v1.5.0] — 2026-10-13

### 🚀 Enhancements & New Features (MINOR)
* **Host & Ollama Model Inventory Manager (`/discovery/hosts`, Compute Nodes Tab 1)** — [docs](docs/infrastructure/inference-nodes.md):
  * Full per-machine inventory probing Ollama `/api/version`, `/api/tags` (installed models with size, family, parameter count, quantization), and `/api/ps` (models actively loaded in VRAM) across `sarrera-node-1`, `sarrera-node-2`, `sarrera-node-3`, and custom registered hosts.
  * Remote model installation (`POST /discovery/hosts/pull`) with background streaming progress and remote model deletion (`POST /discovery/hosts/delete-model`) per host directly from the portal.
  * One-click **Assign to LiteLLM** dialog on each installed model to publish load-balanced routes (`basic-coder`, `premium-coder`, `premium-reasoning`, or custom aliases) with weight, RPM, and TPM settings.
* **User & Group Model / Node Access Control Matrix (Compute Nodes Tab 3 & Users View)** — [docs](docs/infrastructure/inference-nodes.md):
  * Interactive matrix and `FilterChip` selectors to assign allowed LiteLLM models (`allowed_models`) and allowed physical compute hosts (`allowed_nodes`) per **Client Group** and per **User**, persisted in Authentik attributes and applied to LiteLLM Virtual API Keys.
* **Explicit MFA Switch in User Configuration** — [docs](docs/governance-rbac/mfa.md):
  * Redesigned the Google Authenticator TOTP 2FA management block in the User Configuration dialog as a permanent, clearly labeled `Switch` (`MFA ACTIVADO` / `MFA DESACTIVADO`) with direct QR provisioning and secret regeneration independent of password toggle state.

---

## [v1.4.0] — 2026-10-13

### 🚀 Enhancements & New Features (MINOR)
* **Unified Authentication & Perimeter Security Service (`ai-auth`, `/api/auth/*`)** — [docs](docs/governance-rbac/mfa.md):
  * New zero-dependency Python authentication microservice integrated with Caddy `forward_auth` (`sarrera_session` signed cookies) protecting administrative APIs and internal dashboards.
  * Full **Username / Password + Google Authenticator TOTP (RFC 6238)** sign-in flow for both Platform Administrators and Developers.
  * **Simultaneous Developer Login Form (`/login`)**: Developer login tab displays **Username / Corporate Email**, **Password**, and **Virtual API Key (`sk-...`)** simultaneously without requiring a mode toggle—entering a Virtual API Key authenticates directly without requiring username or password.
  * **Self-Service Account Security Dialog**: Authenticated users and administrators can change their password and configure or rotate their Google Authenticator TOTP 2FA QR code directly from the portal header.
* **Multi-Directory Active Directory (AD) & OpenLDAP Integration (`/api/auth/ldap/*`)** — [docs](docs/governance-rbac/groups-and-tenancy.md):
  * Connect multiple corporate Active Directory or OpenLDAP servers simultaneously with domain mapping, priority ordering, TLS/StartTLS support, and live connection testing.
  * Automatic LDAPv3 Simple Bind authentication and on-the-fly LiteLLM Virtual API Key provisioning mapped to corporate token quotas.
* **100% Token-Based Quota Governance (Zero Currency / Zero Money)** — [docs](docs/governance-rbac/tiers-and-quotas.md):
  * Replaced all monetary (`$` / `EUR`) billing fields across Tiers, Client Groups, Users, and Developer Portal with pure **monthly token quotas** (`max_tokens`, e.g., `1.5M`, `5M`, `10M` tokens) and internal LiteLLM unit conversion (`1 unit = 100,000 tokens`).
* **Langfuse + LiteLLM Token Consumption Analytics (`/api/auth/consumption`)** — [docs](docs/observability/cost-accounting.md):
  * Real-time token consumption aggregation combining LiteLLM counters and Langfuse traces/observations (`prompt_tokens`, `completion_tokens`, `total_tokens`, request counts) broken down by **Company**, **Client Group / Department**, and **Individual User** with interactive filter pills in the Usage & Audit view.
* **Multi-Node Multipass Cluster & Official Docker Hub Images (`cloudresources/sarrera-*`)** — [docs](docs/infrastructure/inference-nodes.md):
  * Added multi-arch Dockerfiles and automated cluster orchestrator (`scripts/deploy-multipass.sh`) deploying `sarrera-node-1` (Control Plane + Gateway) alongside `sarrera-node-2` and `sarrera-node-3` (dedicated Ollama + Prometheus exporter worker nodes).

### 🐛 Bug Fixes & Improvements (PATCH)
* **Flutter Web Password Input & Focus Stability**: Fixed issue where macOS Safari / Keychain autofill overlays blocked keyboard input on CanvasKit password fields (`login_screen.dart`, `login_dialog.dart`, `web/index.html`) and prevented `GoRouter` from resetting focus on login state updates.
* **Cache-Busted Portal Builds (`scripts/build-portal.sh`)**: Added automatic `?v=<timestamp>` cache-busting query strings to `main.dart.js` and `flutter_bootstrap.js` and stripped deprecated service worker settings.

---

## [v1.3.0] — 2026-10-05

### 🚀 Enhancements & New Features (MINOR)
* **Hardware Telemetry with Prometheus (`prometheus.localhost`, `/admin/prometheus/*`)** — [docs](docs/observability/prometheus-telemetry.md):
  * New `ai-prometheus` service (v2.51.0, 15d retention) scraping LiteLLM, `node-exporter` (:9100), `cadvisor` (:8080) and NVIDIA `dcgm-exporter` (:9400).
  * Compute Nodes view now shows live CPU, RAM, disk and GPU usage per node (falls back to "ACCL CPU MODE" on CPU-only nodes).
* **Dynamic Node Discovery Service (`ai-discovery`, `/admin/discovery/*`)**:
  * Python microservice exposing Prometheus HTTP SD endpoints (`/targets/node-exporter`, `/targets/cadvisor`, `/targets/dcgm-exporter`, `/targets/all`).
  * Prometheus targets are derived from nodes registered in LiteLLM: adding/removing a node updates scraping automatically (no hardcoded IPs). GPU targets only when port 9400 is reachable.
* **Compute Node Operations** — [docs](docs/infrastructure/inference-nodes.md):
  * Per-node action icons: health ping, maintenance draining, reboot and terminal/CLI snippets.
* **User MFA (TOTP / QR)** — [docs](docs/governance-rbac/mfa.md):
  * RFC 6238 TOTP 2FA with scannable QR (Google Authenticator, Authy, etc.), manual Base32 key and 6-digit verification.
* **Per-User Quota Source Switch** — [docs](docs/governance-rbac/groups-and-tenancy.md):
  * Users can consume either their own fixed budget or the shared Client Group budget pool (toggle in onboarding dialog and user tables).
* **Platform Services**:
  * Added Prometheus Metrics, Prometheus Targets and Node Discovery to the portal sidebar and dashboard service cards.

### 🐛 Bug Fixes & Improvements (PATCH)
* **User Onboarding 422**: Default `user_role` set to `internal_user` with enum guard against LiteLLM's strict role validation; onboarding errors are now surfaced in the UI.

---

## [v1.2.0] — 2026-10-03

### 🚀 Enhancements & New Features (MINOR)
* **All 6 Platform Services Integrated in Sarrera Governance Portal**:
  * Added quick-launch console cards and sidebar drawer navigation for all 6 core platform services: Sarrera Governance Portal, Open WebUI Chat Portal, LiteLLM Gateway & Key Proxy, Langfuse v2 Audit Suite, Ollama Local Compute Engine & Inspector, and MinIO S3 Object Storage Console.
* **Ollama Local Compute Engine & Model Inspector (`ollama.localhost`)**:
  * Direct integration of containerized `ai-ollama-local` node into Caddy perimeter routing (`https://ollama.localhost/` and `/admin/ollama/*`).
  * Interactive HTML dashboard (`assets/ollama-dashboard.html`) inspecting model weights (`deepseek-r1:14b`, `qwen2.5-coder:32b`, `qwen2.5-coder:7b`, `qwen2.5-coder:0.5b`), quantization format (`Q4_K_M`), parameter count, and storage sizes.
  * Content-negotiated dual-mode routing in Caddy matching `Accept: text/html` for browser inspection while transparently proxying raw REST API (`/api/tags`, `/api/generate`, `/api/chat`) and OpenAI compatibility layer (`/v1/*`) to `ollama-local:11434`.
* **Automated NextAuth SSO Bridge for Langfuse (`audit.localhost/sso`)**:
  * Automated identity handshake bridge (`assets/sso-langfuse.html`) performing real-time CSRF token negotiation, NextAuth credentials exchange with bootstrapped platform credentials, setting `__Secure-next-auth.session-token`, and auto-navigating straight into `/project/proj_sarrera_default`.
* **Caddy Single Sign-On (SSO) & Trusted Header Authentication**:
  * Unified SSO perimeter via Caddy reverse proxy: Injects verified identity headers (`X-User-Email`, `X-User-Name`, `X-User-Role`, `X-User-Groups`) to Open WebUI.
  * Automatic session synchronization across Sarrera Portal, Open WebUI, and Langfuse with zero-friction sign-in and direct platform admin console access.
  * Resolved single-page app (SPA) asset collisions on apex domain by routing to dedicated subdomains (`chat.localhost`, `audit.localhost`, `storage.localhost`, `ollama.localhost`) with clean HTTP 302 redirects.
  * Fixed Langfuse NextAuth reverse proxy integration (`AUTH_TRUST_HOST=true`, `NEXTAUTH_URL=https://audit.${DOMAIN}`) and bootstrapped initial platform administrator (`admin@sarrera.local`) and default organization/project in PostgreSQL.
* **Client Groups, Solo Tenancy & Dual-Level Billing Rollup**:
  * Added Client Group (`group-*`) governance to LiteLLM with dedicated organizational budget ceilings, aliases, and isolated member key allocations.
  * Implemented Solo Tenancy mode ensuring high-value developers or critical departments operate with dedicated compute quotas without pooled budget contention.
  * Built dual-level billing rollup in the Developer Portal displaying individual key spend alongside collective group consumption.
* **Antigravity Skill: Semantic Versioning & Multi-Version Documentation (`semver-versioning`)**:
  * Built dedicated Antigravity skill in `.agents/skills/semver-versioning/` enforcing SemVer 2.0.0 guidelines:
    * **Patch (1.0.X)**: Minor wording adjustments, typo fixes in instructions/code, non-breaking bug fixes.
    * **Minor (1.X.0)**: Adding new references, guides, compatible capabilities, new endpoints or non-breaking features.
    * **Major (X.0.0)**: Drastic behavioral changes, breaking activation structures, breaking API parameters or architectural shifts.
  * Automated version snapshot generation (`docs/vX.Y.Z/`), navigation synchronization (`_navbar.md`, `index.html`), and codebase manifest updates (`api_constants.dart`, `pubspec.yaml`).

### 🐛 Bug Fixes & Improvements (PATCH)
* **Caddy Upstream Host Preservation**: Replaced `{upstream_hostport}` with `{host}` on reverse proxy blocks to ensure NextAuth and SvelteKit receive accurate client host headers.
* **Cross-Subdomain Session Cookies**: Configured `sarrera_user_*` cookies with domain attributes to enable seamless authentication across `*.localhost` subdomains.

---

## [v1.1.0] — 2026-10-03

### 🚀 Enhancements & New Features (MINOR)
* **Flutter Web Governance Portal**: Production-ready UI served natively by Caddy at `/var/www/portal`.
* **Public Landing Page (`/`)**: Value proposition, subscription tiers, interactive IDE setup tabs.
* **Role-Based Authentication (`/login`)**: Developers (`sk-...`) vs Administrators (Master Key).
* **Personal Developer Workspace (`/my-portal`)**: Spend meter, rate limits, whitelisted models.
* **Automated Administrator Provisioning**: Open WebUI and LiteLLM auto-provisioned from `.env`.

---

## [v1.0.0] — 2026-10-01

### 🌟 Initial Platform Release (MAJOR)
* **Consolidated Docker Compose Architecture**: Single `docker-compose.yml` for Caddy, LiteLLM, Langfuse, Open WebUI, PostgreSQL, MinIO, and Ollama.
* **Caddy Reverse Proxy Perimeter**: Unified TLS termination (ports 80/443), security headers, and reverse proxy routing.
* **LiteLLM Gateway & 3-Tier Governance**: `tier-basic`, `tier-standard`, `tier-premium`.
* **Langfuse Observability & Audit Suite**: Distributed LLM trace logging, token cost tracking, MinIO S3 blob storage.
* **Open WebUI Chat Portal**: Multi-user conversational interface connected to LiteLLM `/v1`.
