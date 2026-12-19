---
layout: default
title: Home - Sarrera Documentation
nav_order: 1
description: "Sarrera: Enterprise Local AI Inference Gateway, Access Control (RBAC), Token Quotas, and Heterogeneous GPU/CPU Orchestration"
---

# Sarrera Documentation Portal

<p align="center">
  <img src="assets/sarrera-icon.svg" width="120" height="120" alt="Sarrera Logo" />
</p>

<p align="center">
  <b>Enterprise Local AI Inference Gateway, Access Control (RBAC), Token Quotas, and Heterogeneous GPU/CPU Orchestration</b>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Orchestration-Docker%20Compose-2496ED?logo=docker" alt="Docker Compose" />
  <img src="https://img.shields.io/badge/Gateway-LiteLLM%20Proxy-4B32C3" alt="LiteLLM" />
  <img src="https://img.shields.io/badge/Observability-Langfuse%20v2-000000" alt="Langfuse" />
  <img src="https://img.shields.io/badge/Reverse%20Proxy-Caddy%20v2-1F88C0" alt="Caddy" />
  <img src="https://img.shields.io/badge/Web%20UI-Open%20WebUI-10B981" alt="Open WebUI" />
</p>

---

## 📖 Welcome to Sarrera

**Sarrera** (*"Entryway / Threshold / Portal"* in Basque) is a production-grade, self-hosted platform engineered to deploy a private, secure local AI inference hub for enterprise environments, software engineering teams, and regulated organizations.

It standardizes model access across heterogeneous internal compute clusters (servers equipped with NVIDIA A100/RTX 4090, mid-range GPUs, or CPU nodes running Ollama, vLLM, or TGI), enforces granular role-based access controls (RBAC) with monthly token budgets and rate limits, filters sensitive data with pre-inference Guardrails & Prompt DLP, and provides real-time asynchronous audit telemetry for compliance.

```text
                                        [ Clients ]
                        VS Code (Continue/Cline) │ Web UI (Chat & Admin)
                                                 │
                                                 ▼
                                     ┌───────────────────────┐
                                     │ Reverse Proxy (Caddy) │ :80 / :443 (TLS/mTLS)
                                     └───────────┬───────────┘
                                                 │
    ┌───────────────────────────┬────────────────┴───────────────────────────┬───────────────────────────┐
    ▼                           ▼                                            ▼                           ▼
┌──────────────────┐  ┌──────────────────┐                         ┌──────────────────┐        ┌──────────────────┐
│  Sarrera Hub     │  │  Open WebUI      │                         │  LiteLLM Proxy   │        │  Ollama Local    │
│  (Flutter Web)   │  │  (Chat / SSO)    │                         │  (Gateway / RBAC)│        │  (Model Engine)  │
│  Static :80/:443 │  │  Internal :8080  │                         │  Internal :4000  │        │  Internal :11434 │
└──────────────────┘  └─────────┬────────┘                         └─────────┬────────┘        └─────────┬────────┘
                                │                                            │                           │
                                │                      ┌─────────────────────┼───────────────────────────┘
                                │                      │ (Async Callback)    │
                                │                      ▼                     ▼
                                │          ┌───────────────────────┐   [GPU Cluster / vLLM Nodes]
                                │          │   Langfuse Observ.    │  (A100 / RTX 4090 / Cloud)
                                │          │   (Prompts & Metrics) │    :11434 / :8000
                                │          │   Internal :3000      │
                                │          └───────────┬───────────┘
                                │                      │
                                └──────────────────┬───┴───────────────┐
                                                   │                   │
                                                   ▼                   ▼
                                       ┌──────────────────┐ ┌──────────────────┐
                                       │   PostgreSQL 16  │ │  MinIO S3 Store  │
                                       │   (DB :5432)     │ │  (Trace Storage) │
                                       └──────────────────┘ └──────────────────┘
```

---

## 🧭 Documentation Map

| Section | Description | Key Topics |
| :--- | :--- | :--- |
| [🚀 Getting Started](getting-started/quickstart.md) | Initial setup and verification | [Quickstart](getting-started/quickstart.md) · [Architecture](getting-started/architecture.md) · [Prerequisites](getting-started/prerequisites.md) |
| [⚙️ Configuration](configuration/docker-compose.md) | Service definitions and environment | [Docker Compose](configuration/docker-compose.md) · [LiteLLM Config](configuration/litellm.md) · [Caddy TLS & SSO](configuration/caddy.md) · [Env Variables](configuration/environment-variables.md) |
| [🛡️ Governance & RBAC](governance-rbac/tiers-and-quotas.md) | Multi-tier policies, tenancy, agents, DLP & compliance | [Agent Substrate](governance-rbac/agent-substrate.md) · [3-Layer Policies & Service Accounts](governance-rbac/policies-and-service-accounts.md) · [Smart Model Router](governance-rbac/smart-model-router.md) · [Guardrails & Prompt DLP](governance-rbac/guardrails-dlp.md) · [Client Groups & Tenancy](governance-rbac/groups-and-tenancy.md) · [Tiers & Quotas](governance-rbac/tiers-and-quotas.md) · [Key Management](governance-rbac/key-management.md) · [MFA](governance-rbac/mfa.md) · [EU Security Compliance](governance-rbac/eu-security-compliance.md) |
| [📊 Observability](observability/langfuse.md) | Auditing and usage telemetry | [Langfuse Setup & SSO](observability/langfuse.md) · [Tracing & Metrics](observability/tracing-and-metrics.md) · [Cost Tracking](observability/cost-accounting.md) · [Prometheus Telemetry](observability/prometheus-telemetry.md) · [Control Plane Ops & CSV Reports](operations/control-plane-ops.md) |
| [💻 Client Integration](clients/vscode-continue.md) | Connecting developer tooling & AI operators | [VS Code Continue](clients/vscode-continue.md) · [Cline & Roo Code](clients/cline-and-roo.md) · [Open WebUI](clients/open-webui.md) · [REST API / cURL](clients/curl-api.md) · [MCP Server & SRE Skills](clients/mcp-server-and-skills.md) |
| [🖥️ Infrastructure](infrastructure/inference-nodes.md) | Hardware orchestration, pools & sizing | [Inference Nodes & Local Engine](infrastructure/inference-nodes.md) · [Node Pools & VRAM Sizing](infrastructure/node-pools-and-sizing.md) · [Load Balancing Policies](infrastructure/load-balancing.md) |
| [🛠️ Operations & Runbooks](operations/scripts-reference.md) | Maintenance and debugging | [CLI Scripts Reference](operations/scripts-reference.md) · [Backup & Maintenance](operations/maintenance.md) · [Troubleshooting](operations/troubleshooting.md) |
| [🏷️ Release & Versioning](operations/versioning.md) | SemVer governance and release history | [Versioning Policy (SemVer)](operations/versioning.md) · [Changelog & History](operations/changelog.md) |

---

## 🔑 Key Features At a Glance

- **Sovereign Agent Substrate (`ai-agents`, v1.12.0)**: Zero-dependency, non-root (`USER sarrera`) durable agent runtime featuring a SHA-256 **Effect Journal**, `ToolRisk` tiers + **Human-in-the-Loop (`DurableApproval`)** gates, collaborative versioned artifacts (`HTTP 409`), outline-first workspace documents, SSRF-hardened MCP connectors, scheduled tasks, GDPR Art. 17 memory erasure, and OpenAI-compatible `agent/<slug>` endpoints routed 100% through `ai-discovery:8001/v1`.
- **Portal Settings, 5 Themes & 4-Language i18n (v1.11.0)**: Instant switching across 5 visual themes and 4 languages (`es`, `en`, `eu`, `ca`).
- **Smart Model Router (v1.10.0)**: Hybrid intent classification (`sarrera-auto` / `override` / `load_balance_only`) across 7 categories with live VRAM/slot scoring.
- **Pre-Inference Guardrails & Prompt DLP Engine (v1.9.0)**: Zero-bypass prompt inspection across IDEs and Open WebUI with **23 built-in detectors** (Spanish DNI/NIE/CIF/NSS, IBAN MOD-97, Luhn cards, cloud/code secrets, **Cloudflare Zero Trust DLP Predefined Profiles**, and **Cloudflare AI Gateway Guardrails `P1` + `S1–S14`**), strict **Global Override > User > Group** policy precedence, `block` / `redact` / `audit` actions, interactive Rule Editor with 1-click Cloudflare presets, JSON Import/Export, Live DLP Playground, and automatic SHA-256 SIEM logging.
- **EU Regulatory Compliance & SHA-256 SIEM Governance (v1.8.0)**: Real-time posture auditing for **NIS2**, **DORA**, **CRA** (CycloneDX 1.5 SBOM), **RGPD Art. 32/33**, **EUCS**, **ISO 27001**, and **ENS ALTA**, tamper-evident SHA-256 `CEF:0` SIEM audit log, 24h/72h NIS2 incident reporting, and encrypted 3-2-1 backups.
- **Real-Time Capacity, Priority Queue & QoS Saturation Engine (v1.7.0)**: Per-node and per-tier concurrent slot management (`Premium > Standard > Basic`), 4 selectable saturation policies (`queue_notify` SSE live queue position, `overflow_fallback`, `queue_silent`, `fast_reject_429`), and 1-click burst simulation.
- **OpenAI-Compatible Gateway**: Standard `/v1/chat/completions` API endpoint works out-of-the-box with any standard OpenAI SDK, LangChain, LlamaIndex, or IDE extension.
- **Enterprise Multi-Tenancy & Client Groups**: Support for B2B Corporate Client Groups with pooled budget caps and member-level sub-accounting, alongside B2C Solo Developer subscriptions.
- **Universal Perimeter Authentication, Single Sign-On (SSO) & Per-Portal RBAC (v1.6.0)**: Mandatory Caddy `forward_auth` across all 7 platform portals (`chat`, `langfuse`, `litellm`, `ollama`, `minio`, `prometheus`, `discovery`), cross-subdomain Single Sign-On (`/auth/sso?portal=<id>` -> `/__sarrera_sso`) with automatic session handshakes for Open WebUI, Langfuse v2, MinIO Console, and LiteLLM UI, and one-by-one `allowed_portals` RBAC checkboxes per Client Group and per User.
- **Global Text Selection Across All Portal Interfaces (v1.5.1)**: Full mouse selection and copy (`Cmd+C` / `Ctrl+C`) across all Flutter Web CanvasKit dashboards, tables, cards, and modals via `SelectionArea`.
- **Host & Ollama Model Inventory Manager & User/Group Access Matrix (v1.5.0)**: Full 3-tier orchestration (`Host / Machine` -> `Installed Ollama Models & LiteLLM Routes` -> `User & Group Portal/Model/Node Access Permissions`) with remote model pull/delete per host and interactive permission matrices.
- **Multi-Directory AD / OpenLDAP & Unified Auth Service (v1.4.0)**: Zero-dependency authentication microservice (`ai-auth`) supporting simultaneous Active Directory / OpenLDAP servers, Username/Password + Google Authenticator TOTP 2FA, and direct Virtual API Key (`sk-...`) login on a single unified screen.
- **100% Token-Based Quotas & Langfuse Consumption Leaderboard (v1.4.0)**: Pure token-based monthly quotas (zero currency/money) with real-time Langfuse + LiteLLM token aggregation broken down by Company, Client Group, and User.
- **Live Hardware Telemetry (v1.3.0+)**: Prometheus + dynamic HTTP service discovery show per-node CPU, RAM, disk and NVIDIA GPU usage; nodes registered/removed in the portal are scraped automatically.
- **Node Operations (v1.3.0)**: Health ping, traffic draining for maintenance, terminal access and reboot runbooks per compute node.
- **MFA & Flexible Quotas (v1.3.0)**: TOTP two-factor authentication via QR with a permanent, clearly labeled MFA Switch, and a per-user switch between individual quota and group budget pool.
- **Local Heterogeneous Compute Engine**: Containerized local Ollama node (`ai-ollama-local`) supporting `deepseek-r1:14b`, `qwen2.5-coder:32b`, `qwen2.5-coder:7b`, and `qwen2.5-coder:0.5b` with live web inspector at `https://ollama.localhost/`.
- **Subscription Tiers & Quota Controls**: Dynamic multi-tier model (`tier-basic`, `tier-standard`, `tier-premium`) with automatic model whitelisting, monthly token budgets, RPM/TPM rate limits, and real-time spend tracking.
- **Heterogeneous Hardware Routing**: Dynamic `least-busy` load balancing across servers with varying GPU/CPU capacities, with automatic fallback and retry policies.
- **Zero-Latency Audit Logging**: Native asynchronous callbacks to Langfuse record every prompt, response, latency, token count, and department cost tag without blocking client responses.
- **Automated TLS & Security Perimeter**: Single reverse proxy entrypoint using Caddy with internal container network isolation and automatic SSL/TLS termination.
- **Semantic Versioning (SemVer 2.0.0)**: Frozen multi-version documentation snapshots (`docs/vX.Y.Z/`) with GitHub Pages compatibility (`.nojekyll`) and interactive version switcher.
- **Automated CLI Tooling**: Ready-to-run bash scripts for bootstrapping tiers, provisioning user keys, and executing end-to-end smoke tests.
