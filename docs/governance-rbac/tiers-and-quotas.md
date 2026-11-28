# Subscription Tiers & Token Quotas

To prevent runaway costs and protect physical GPU clusters from saturation, Sarrera establishes a multi-tier subscription model implemented via **LiteLLM Teams**.

---

## Tier Architecture

Each developer or service account is issued a virtual API key bound to a specific **Team**. The Team enforces:
1. **Model Whitelisting**: Strict list of abstract model names the key is allowed to call.
2. **Monthly Budget Cap**: Maximum financial or virtual spend permitted within a 30-day sliding window.
3. **Throughput Guardrails**: Maximum requests per minute (RPM) and tokens per minute (TPM).

---

## 3-Tier Enterprise Specifications

```text
┌───────────────────────────────────────────────────────────────────────────────┐
│                           SARRERA SUBSCRIPTION TIERS                          │
├───────────────────────┬───────────────────────────────┬───────────────────────┤
│      tier-basic       │         tier-standard         │     tier-premium      │
│   (Junior / Entry)    │        (Pro / Standard)       │     (Lead / Expert)   │
├───────────────────────┼───────────────────────────────┼───────────────────────┤
│ • basic-coder (7B)    │ • basic-coder (7B)            │ • basic-coder (7B)    │
│                       │ • premium-coder (32B)         │ • premium-coder (32B) │
│                       │                               │ • premium-reasoning   │
│                       │                               │   (DeepSeek-R1)       │
├───────────────────────┼───────────────────────────────┼───────────────────────┤
│ Budget: 15 EUR/month  │ Budget: 50 EUR/month          │ Budget: 100 EUR/month │
│ 60 RPM · 30k TPM      │ 120 RPM · 60k TPM             │ 180 RPM · 120k TPM    │
└───────────────────────┴───────────────────────────────┴───────────────────────┘
```

---

### 1. `tier-basic` (Basic Dev Subscription)
Designed for junior developers, routine code autocomplete, documentation lookups, and unit test generation:

| Parameter | Value | Description |
| :--- | :--- | :--- |
| **Team ID** | `tier-basic` | Internal identifier |
| **Team Alias** | *Basic Dev Subscription* | Display name in dashboard |
| **Permitted Models** | `["basic-coder"]` | Access restricted to 7B coding models |
| **Monthly Budget** | **15.00 EUR** / 30 days | Spend limit (`max_budget`) |
| **Budget Window** | `30d` | Sliding 30-day reset cycle |
| **RPM Limit** | **60 requests/minute** | Rate limit per user key |
| **TPM Limit** | **30,000 tokens/minute** | Throughput limit per user key |
| **Hardware Routing** | Standard GPU (weight 8) + CPU Cluster (weight 2) | Mid-range compute targets |

---

### 2. `tier-standard` (Standard Dev Subscription)
Designed for experienced software engineers, feature implementation, refactoring, and multi-turn chat:

| Parameter | Value | Description |
| :--- | :--- | :--- |
| **Team ID** | `tier-standard` | Internal identifier |
| **Team Alias** | *Standard Dev Subscription* | Display name in dashboard |
| **Permitted Models** | `["basic-coder", "premium-coder"]` | Access to 7B fast coder and 32B high-capacity coder |
| **Monthly Budget** | **50.00 EUR** / 30 days | Spend limit (`max_budget`) |
| **Budget Window** | `30d` | Sliding 30-day reset cycle |
| **RPM Limit** | **120 requests/minute** | Rate limit per user key |
| **TPM Limit** | **60,000 tokens/minute** | Throughput limit per user key |
| **Hardware Routing** | Standard GPU + Premium GPU | Mixed compute targets |

---

### 3. `tier-premium` (Premium AI Dev Subscription)
Designed for tech leads, software architects, complex multi-file refactoring, and deep reasoning tasks:

| Parameter | Value | Description |
| :--- | :--- | :--- |
| **Team ID** | `tier-premium` | Internal identifier |
| **Team Alias** | *Premium AI Dev Subscription* | Display name in dashboard |
| **Permitted Models** | `["premium-coder", "premium-reasoning", "basic-coder"]` | Full access to 32B models, DeepSeek-R1, and 7B |
| **Monthly Budget** | **100.00 EUR** / 30 days | Spend limit (`max_budget`) |
| **Budget Window** | `30d` | Sliding 30-day reset cycle |
| **RPM Limit** | **180 requests/minute** | High throughput limit |
| **TPM Limit** | **120,000 tokens/minute** | High token throughput |
| **Hardware Routing** | Premium GPU (NVIDIA A100 / RTX 4090) with fallback to Standard | High-end compute targets |

---

## Automatic Enforcement

When a developer sends a request with an `Authorization: Bearer sk-...` header:

1. **Model Validation**: LiteLLM checks if the requested model (e.g., `premium-reasoning`) is present in the key's team `models` whitelist.
   - If not allowed (e.g. a `tier-standard` key requesting `premium-reasoning`), LiteLLM immediately returns **`HTTP 403 Forbidden`** (`Model Not Allowed for Team tier-standard`).
   - The backend GPU cluster never receives or processes the unauthorized query.
2. **Quota Tracking**: LiteLLM checks the accumulated spend for the current 30-day window.
   - If accumulated spend exceeds `max_budget`, LiteLLM returns **`HTTP 400 Bad Request`** (`Budget Exceeded`).
3. **Rate Limiting**: If requests arrive faster than the defined RPM or TPM, LiteLLM returns **`HTTP 429 Too Many Requests`**.

---

## Model Selection: Tier Governance vs. IDE Client Choice

A common question in enterprise AI architecture is: *Should models be statically locked to a Tier, or should the developer be able to choose models dynamically in VS Code?*

Sarrera adopts a **hybrid governance model** that combines administrative policy with developer ergonomics:

```text
┌─────────────────────────────────────────────────────────────┐
│ 1. Administrative Tier Definition (LiteLLM Policy)          │
│    - tier-basic:    whitelists ["basic-coder"]              │
│    - tier-standard: whitelists ["basic-coder", "premium-coder"]│
│    - tier-premium:  whitelists ["basic-coder", "premium-coder",│
│                                "premium-reasoning"]         │
└──────────────────────────────┬──────────────────────────────┘
                               │ Virtual Key & Policy
                               ▼
┌─────────────────────────────────────────────────────────────┐
│ 2. Developer Workspace Configuration (VS Code Continue)     │
│    Developer adds all authorized models to ~/.continue/config.json
│    - Title: "Fast Coder (7B)"   -> model: "basic-coder"     │
│    - Title: "Deep Coder (32B)"  -> model: "premium-coder"   │
└──────────────────────────────┬──────────────────────────────┘
                               │ Model Dropdown in IDE
                               ▼
┌─────────────────────────────────────────────────────────────┐
│ 3. Runtime Resolution & RBAC Gatekeeper                     │
│    - Authorized Model: Translated to Ollama physical tag    │
│      (e.g., basic-coder -> ollama/qwen2.5-coder:7b)         │
│    - Unauthorized Model: Edge rejected with HTTP 403        │
└─────────────────────────────────────────────────────────────┘
```

### Why This Design is Optimal

1. **Autonomous IDE Switching**: Developers in Standard or Premium tiers do not need administrative intervention to change models. In VS Code Continue or Cursor, they use the dropdown to pick `basic-coder` (for lightweight, sub-second tab completions) and switch to `premium-coder` (for complex architecture questions) in a single click.
2. **Total Hardware Abstraction**: Developers never specify backend IP addresses, GPU port numbers, or raw GGUF filenames (e.g. `qwen2.5-coder:32b-instruct-q4_K_M`). They interact exclusively with canonical virtual identifiers (`basic-coder`, `premium-coder`).
3. **Zero IDE Reconfiguration on Upgrades**: If your infrastructure team replaces an Ollama node with a multi-GPU vLLM cluster or upgrades 7B models from Qwen 2.5 to Qwen 3, only [`config/litellm-config.yaml`](file:///Users/mario/repositorios/sarrera/config/litellm-config.yaml) is updated. No changes are required in any developer's local VS Code configuration.
4. **Automated Workspace Sync**: When a developer signs into Sarrera's **Developer Portal (`/my-portal`)**, the system inspects their assigned Tier and generates their ready-to-copy `~/.continue/config.json` containing only the models they are authorized to run.

---

## Real-Time Capacity, Priority Queues & Saturation Policies

> [!NOTE] **Available since v1.7.0.**

When incoming concurrent inference requests exceed the available physical compute slots across `sarrera-node-1`, `sarrera-node-2`, `sarrera-node-3`, or custom hosts, Sarrera's **QoS & Priority Queue Gatekeeper** (`/admin/discovery/qos/*` & `/capacity`) manages saturation dynamically:

1. **`queue_notify` (Priority Queue + Live Client SSE Notification — Default)**:
   - Requests are placed in a priority queue ordered by Tier weight (`tier-premium: 100` > `tier-standard: 50` > `tier-basic: 10`).
   - Streaming clients (`stream: true` in Open WebUI or VS Code Continue/Cline) immediately receive an SSE status update showing their exact queue position and priority level (`⏳ [Sarrera QoS] Todos los nodos están ocupados... Posición #X en cola`), followed by an automatic node assignment notification as soon as a slot frees up.
2. **`overflow_fallback` (Intelligent Node/Model Overflow)**:
   - When all slots for the requested model are at 100% capacity, Sarrera automatically redirects the request to the Tier's configured fallback model/node if free slots are available, avoiding queue wait times.
3. **`queue_silent` (Silent Priority Queue)**:
   - Holds the HTTP connection in Tier priority order until a compute slot opens without injecting status text into the completion stream.
4. **`fast_reject_429` (Immediate HTTP 429 Rejection)**:
   - Immediately rejects excess concurrent requests with `HTTP 429 Too Many Requests` (`sarrera_capacity_exceeded`) when node or Tier concurrency reaches 100%.

Administrators can monitor live slot usage, adjust per-machine maximum concurrent slots (`[-]` / `[+]`), customize per-Tier queue policies, and trigger multi-tier saturation simulations from the **Capacity & Queues (`/capacity`)** view in the Sarrera Control Panel.

