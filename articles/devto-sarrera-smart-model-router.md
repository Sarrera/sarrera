---
title: "Smart Model Router for Self-Hosted LLMs: Hybrid Intent Classification, RBAC & Live VRAM Awareness"
published: false
description: "Stop making developers guess between 7B, reasoning, and 32B coding models. Route every AI request automatically using sub-2ms heuristics, optional local Mini-LLM, RBAC, and live Ollama VRAM telemetry."
tags: ai, llm, architecture, opensource
canonical_url: https://github.com/Sarrera/sarrera/blob/main/docs/governance-rbac/smart-model-router.md
cover_image: https://raw.githubusercontent.com/Sarrera/sarrera/main/assets/cover-devto-smart-model-router.jpg
---

Once an engineering team self-hosts multiple LLMs—say a fast `7B` coding model (`basic-coder`), a chain-of-thought reasoning model (`premium-reasoning`), and a heavyweight `32B` architecture model (`premium-coder`)—a subtle UX and capacity problem shows up immediately:

> **Developers don't want to manually switch models before every single prompt.**

If they leave a `32B` model selected all day, simple questions and quick bash one-liners waste precious high-end GPU slots and increase latency for everyone. If they leave a `7B` model selected, multi-file refactors and architectural trade-off analyses fall short.

To solve this cleanly, we added a **Smart Model Router** to **[Sarrera](https://github.com/Sarrera/sarrera)** (`v1.10.0`)—our open-source, self-hosted Enterprise AI Inference Gateway.

Instead of spinning up a separate proxy hop, the router runs directly inside Sarrera's unified `/v1/*` Gatekeeper—right after **Guardrails & Prompt DLP** and right before **QoS Capacity & Priority Queuing**.

---

## 🧭 Where Smart Routing Fits in the Inference Pipeline

In Sarrera, both IDE assistants (**VS Code Continue, Cline, Roo Code, Cursor**) and the internal chat portal (**Open WebUI**) already flow through the same zero-bypass Gatekeeper (`services/discovery`):

```text
  [ Open WebUI / VS Code Continue / Cline / cURL ]
                        │
                        ▼
  1. Identity, Tier & RBAC (_resolve_request_identity)
     └─ Resolves user, groups, tier & allowed_models from LiteLLM key / SSO
                        │
                        ▼
  2. Guardrails & Prompt DLP (guardrails_engine.py)
     └─ Blocks or redacts PII/secrets/injections BEFORE touching compute
                        │
                        ▼
  3. Smart Model Router (router_engine.py)  ◀── NEW in v1.10.0
     ├─ Mode check: auto_only | override | load_balance_only
     ├─ Hybrid classifier: <2 ms heuristic + optional local Mini-LLM
     └─ Scores eligible models by capability, RBAC, free QoS slots & VRAM
                        │
                        ▼
  4. QoS Capacity & Priority Queue (app.py)
     └─ Assigns compute node slot, queues by Tier, or overflows on saturation
                        │
                        ▼
  5. LiteLLM Proxy ──▶ Ollama / External Providers ──▶ Langfuse & Prometheus
```

Running the router **after Guardrails** guarantees that blocked prompts never waste classification compute or GPU slots, and running it **before QoS** ensures the scheduler reserves a slot on the exact compute node serving the chosen model.

Sarrera also intercepts `GET /v1/models` to automatically expose a virtual model called **`sarrera-auto`**, so users can select it right out of the box in Open WebUI, Continue, or Cline.

---

## ⚙️ Three Selectable Routing Modes

Not every organization wants the gateway rewriting explicit model selections—and sometimes teams want pure cluster load balancing without prompt inspection. Sarrera lets admins switch dynamically between **three operational modes**:

| Mode | Behavior | Best For |
| :--- | :--- | :--- |
| **Mode A · `auto_only`** *(Default)* | Routes only when the client requests `sarrera-auto` (or omits the model / passes `auto`). Explicit model choices pass through untouched. | Gradual adoption: users opt into `sarrera-auto` while power users can still pin specific models. |
| **Mode B · `override`** | Evaluates **every** incoming inference request and routes it to the optimal model for the task, excluding models in `bypass_models`. | Organizations enforcing automatic cost/quality optimization across all IDE & chat traffic. |
| **Mode C · `load_balance_only`** | Skips prompt intent classification completely and distributes traffic across healthy, least-busy models with warm-VRAM tie-breaking (`lb_scope`: `all` or `auto_only`). | Pure horizontal throughput & resilience when model homogeneity or latency matters more than intent routing. |

---

## 🧠 Two-Stage Hybrid Intent Classifier

When running in `auto_only` or `override` mode, Sarrera classifies requests using a **two-stage hybrid pipeline** that keeps latency negligible for clear prompts while staying accurate on ambiguous ones:

### Stage 1: Sub-2ms Deterministic Heuristics
A zero-dependency classifier inspects multimodal attachments, `tools`/`functions` schemas, estimated token counts, code fences, and bilingual (English + Spanish) technical/reasoning signals across **7 task categories**:

1. **`vision_multimodal`** — Requests containing `image_url`, `input_image`, or base64 data images.
2. **`tool_calling`** — Agentic requests carrying `tools` / `functions` schemas (Cline, Roo Code, function agents).
3. **`coding_complex`** — Multi-file refactors, concurrency, race conditions, Kubernetes/Terraform, advanced SQL, debugging stack traces.
4. **`reasoning_math`** — Step-by-step proofs, system design trade-offs, mathematical reasoning, deep analysis.
5. **`coding_simple`** — Short snippets, regexes, CLI one-liners (`curl`, `jq`, `grep`), quick syntax questions.
6. **`long_context`** — Prompts exceeding `long_context_token_threshold` (default `3,000` tokens).
7. **`general_chat`** — Everyday Q&A, drafting, summaries, translation.

### Stage 2: Optional Local Mini-LLM Fallback
For mid-length, ambiguous prompts where heuristic confidence falls below `confidence_threshold` (default `0.72`), Sarrera can optionally invoke a fast local Mini-LLM (`1B–3B` via **LiteLLM** or direct **Ollama** `/api/generate`) with a strict timeout (default `2.5s`) returning structured JSON (`{"category": ..., "confidence": ..., "reason": ...}`).

If the Mini-LLM times out or fails to parse, Sarrera increments `llm_classifier_fallbacks` and falls back seamlessly to the heuristic classification—never blocking the user request.

---

## 🎯 Optimization Strategies, RBAC & Live VRAM Awareness

Once the intent category is known, Sarrera scores every discovered LiteLLM model across four dimensions:

- **Task Capability** (model profile + per-category preferred/fallback boost)
- **Live Cluster Health & Free QoS Slots** (from `discovery` node probes + active in-flight slots)
- **Warm VRAM Status** (from Ollama `/api/ps` `running_models`—knowing which weights are already loaded in GPU memory)
- **Cost Tier & Speed Score**

Admins can switch between **four optimization strategies**:
- **`balanced`** *(Default)*: Weighs task capability (`56%`), free slots (`22%`), warm VRAM (`11%`), and cost/speed (`11%`).
- **`quality_first`**: Prioritizes the highest-scoring model for the task (`72%`).
- **`cost_speed`**: Favors smaller, faster, lower-cost models (`48%` efficiency) when capable.
- **`vram_warm`**: Strongly favors models already warm in GPU VRAM (`45%`) to eliminate cold-load stalls.

Crucially, **RBAC and Tier boundaries are never bypassed**:
- If `respect_allowed_models` is enabled, a user's LiteLLM virtual key `allowed_models` list strictly constrains the candidate pool.
- If `respect_tier_limits` is enabled, a `tier-basic` user will never be routed to a `tier-premium`-only model.

---

## 🔍 Full Client Transparency & Langfuse Observability

When a gateway switches models on a user's behalf, silent magic creates confusion. Sarrera makes every routing decision **100% transparent**:

1. **Optional SSE Stream Notification** (for streaming chat & IDE clients):
   ```text
   > 🧭 **[Sarrera Router]** Modelo seleccionado: `premium-coder` (Código Complejo & Refactor · 92% [Heurístico] · Nodo `sarrera-node-2` libre · Estrategia `balanced` · 1.4 ms)
   ```
2. **ASCII-Safe HTTP Response Headers** on every streaming and non-streaming response:
   - `X-Sarrera-Router-Decision`: `routed` | `load_balanced` | `passthrough`
   - `X-Sarrera-Router-Mode`: `auto_only` | `override` | `load_balance_only` | `disabled`
   - `X-Sarrera-Router-Strategy`: `balanced` | `quality_first` | `cost_speed` | `vram_warm`
   - `X-Sarrera-Router-Original-Model` / `X-Sarrera-Router-Model`
   - `X-Sarrera-Router-Category` / `X-Sarrera-Router-Classifier` / `X-Sarrera-Router-Confidence`
   - `X-Sarrera-Router-Node` / `X-Sarrera-Router-Reason`
3. **Langfuse Trace Metadata**: Automatically attaches `metadata.sarrera_router` so observability traces capture which model was requested vs. selected, confidence, node, and routing latency.

---

## 🎛️ Admin Portal & Live Routing Simulator

In the Sarrera Flutter Web Portal, **Smart Model Router** (`/router`) ships with four tabs in the collapsible sidebar:

1. **Modo & Estrategia**: Toggle master routing, apply 1-click presets (*Balanced Enterprise*, *Max Quality*, *Cost & Warm VRAM*, *Load Balance Only*), switch Mode A/B/C, configure the hybrid Mini-LLM classifier, and map each of the 7 categories to preferred + fallback models.
2. **Modelos & Perfiles**: Inspect live node slots and `VRAM CALIENTE` badges per LiteLLM model, configure minimum tiers, cost tiers, eligibility, and `bypass_models`.
3. **Simulador en Vivo**: Test real prompts (or simulate image/tool payloads) against live cluster telemetry to inspect the exact candidate ranking table, rejection reasons, SSE banner preview, and HTTP headers before changing production settings.
4. **Analítica & Historial**: Real-time KPIs (total evaluated, routed vs. load-balanced, Mini-LLM hit rate, average latency) and recent decision logs.

---

## 🚀 Try It via API

Point any OpenAI-compatible client to Sarrera and pass `"model": "sarrera-auto"`:

```bash
curl -k https://localhost/v1/chat/completions \
  -H "Authorization: Bearer sk-your-virtual-key" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "sarrera-auto",
    "stream": true,
    "messages": [
      {
        "role": "user",
        "content": "Refactor this FastAPI worker using asyncio to prevent race conditions in PostgreSQL."
      }
    ]
  }'
```

---

## 📦 Open Source & Self-Hosted

Smart Model Router is available now in **[Sarrera v1.10.0](https://github.com/Sarrera/sarrera)** alongside Pre-Inference Guardrails & Prompt DLP, QoS Priority Queuing, LiteLLM, Ollama, Langfuse, and Prometheus telemetry.

- **Repository**: [github.com/Sarrera/sarrera](https://github.com/Sarrera/sarrera)
- **Smart Model Router Docs**: [docs/governance-rbac/smart-model-router.md](https://github.com/Sarrera/sarrera/blob/main/docs/governance-rbac/smart-model-router.md)

If you're running self-hosted LLMs across heterogeneous GPUs or mixed model tiers, I'd love to hear how you route between fast local models and heavier reasoning/coding models!
