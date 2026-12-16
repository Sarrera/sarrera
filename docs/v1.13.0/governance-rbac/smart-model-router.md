# Smart Model Router

> [!NOTE] **Available since v1.10.0.**

Sarrera includes an in-process **Smart Model Router** (`services/discovery/router_engine.py`) inside the unified `/v1/*` Gatekeeper. Every inference request passes through a deterministic, zero-bypass pipeline before reaching LiteLLM, Ollama, or Langfuse:

```
Client (Open WebUI / Continue / Cline / API)
  │
  ▼
1. Identity, Tier & RBAC (_resolve_request_identity)
  │   Resolves user, groups, tier & allowed_models from LiteLLM key / SSO headers
  ▼
2. Guardrails & Prompt DLP (guardrails_engine.py)
  │   Blocks or redacts PII/secrets/injections BEFORE routing or GPU allocation
  ▼
3. Smart Model Router (router_engine.py)
  │   Classifies intent + evaluates model capabilities, RBAC, free slots & VRAM
  ▼
4. QoS Capacity & Priority Queue (app.py)
  │   Assigns compute slot, queues by Tier priority, or overflows on saturation
  ▼
5. LiteLLM Proxy ──▶ Ollama / External Providers ──▶ Langfuse & Prometheus
```

---

## 1. Routing Modes

Administrators can switch between **three operational modes** (plus master enable/disable) in **Smart Model Router → Modo & Estrategia** or via `POST /admin/discovery/router/config`:

| Mode | Identifier | Behavior |
| :--- | :--- | :--- |
| **Mode A · Solo `sarrera-auto`** *(Default)* | `auto_only` | Routes only when the client requests the virtual model `sarrera-auto` (or `auto` / empty). Explicit model names pass through unchanged. |
| **Mode B · Override Global** | `override` | Evaluates and routes **all** incoming requests to the optimal model for the detected task, excluding models listed in `bypass_models`. |
| **Mode C · Solo Balanceo** | `load_balance_only` | Skips prompt content classification and distributes requests across the healthiest, least-busy eligible models (with VRAM-warm tie-breaking and round-robin). Configurable `lb_scope`: `all` or `auto_only`. |

---

## 2. Hybrid Intent Classifier

When running in `auto_only` or `override` mode, Sarrera uses a **two-stage hybrid classifier**:

1. **Deterministic Heuristic Stage (< 2 ms)**:
   Inspects attachments (`image_url` / `input_image`), `tools`/`functions` schemas, estimated token count, code fences, and bilingual (Spanish/English) technical & reasoning signals across **7 task categories**:
   * `vision_multimodal` — Multimodal / images / OCR
   * `tool_calling` — Function calling & agentic schemas
   * `coding_complex` — Architecture, multi-file debugging, Kubernetes/SQL/concurrency
   * `reasoning_math` — Step-by-step analysis, proofs, trade-offs, system design
   * `coding_simple` — Short scripts, CLI commands, syntax snippets
   * `long_context` — Prompts exceeding `long_context_token_threshold` (default `3000` tokens)
   * `general_chat` — Everyday Q&A, drafting, summaries, translation

2. **Optional Local Mini-LLM Stage (Fallback on Ambiguity)**:
   When `llm_classifier.enabled` is `true` and heuristic confidence falls below `confidence_threshold` (default `0.72`), Sarrera queries a fast local model (via **LiteLLM** or direct **Ollama**) with a strict timeout (`timeout_sec`, default `2.5s`) to disambiguate the prompt. On timeout or parse error, it falls back seamlessly to the heuristic category.

---

## 3. Optimization Strategies & RBAC Governance

Eligible models are filtered by `respect_allowed_models` (LiteLLM Virtual Key `allowed_models`), `respect_tier_limits` (`min_tier` vs caller tier), and node reachability, then ranked using one of 4 strategies:

* `balanced` *(Default)* — Balances task capability (56%), free QoS slots (22%), warm VRAM (11%), and cost/speed efficiency (11%).
* `quality_first` — Prioritizes the highest-scoring model for the category (72% weight).
* `cost_speed` — Favors smaller, faster, lower-cost models (`cost_tier=1`, high `speed_score`) whenever capable.
* `vram_warm` — Strongly favors models already loaded in GPU VRAM (`running_models` from Ollama `/api/ps`) to avoid cold-start latency.

---

## 4. Client Transparency & Auditing

When `notify_client_on_route` is enabled:

* **Streaming SSE Notification**: Injects a concise banner at the start of the stream:
  ```text
  > 🧭 [Sarrera Router] Modelo seleccionado: `premium-coder` (Código Complejo & Refactor · 92% [Heurístico] · Nodo `sarrera-node-2` libre · Estrategia `balanced` · 1.4 ms)
  ```
* **HTTP Response Headers** (ASCII-safe on all streaming & non-streaming responses):
  * `X-Sarrera-Router-Decision`: `routed` | `load_balanced` | `passthrough`
  * `X-Sarrera-Router-Mode`: `auto_only` | `override` | `load_balance_only` | `disabled`
  * `X-Sarrera-Router-Strategy`: `balanced` | `quality_first` | `cost_speed` | `vram_warm`
  * `X-Sarrera-Router-Original-Model` / `X-Sarrera-Router-Model`
  * `X-Sarrera-Router-Category` / `X-Sarrera-Router-Classifier` / `X-Sarrera-Router-Confidence`
  * `X-Sarrera-Router-Node` / `X-Sarrera-Router-Reason`
* **Langfuse Trace Metadata**: When `inject_langfuse_metadata` is active, attaches `metadata.sarrera_router` to the upstream request so every Langfuse trace records the routing decision.

---

## 5. Client Usage & Admin API

### Using `sarrera-auto` via OpenAI-compatible API
```bash
curl -k https://localhost/v1/chat/completions \
  -H "Authorization: Bearer sk-your-virtual-key" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "sarrera-auto",
    "stream": true,
    "messages": [{"role": "user", "content": "Refactoriza este servicio FastAPI con asyncio"}]
  }'
```
When `expose_virtual_model` is enabled, `GET /v1/models` automatically exposes `sarrera-auto` inside **Open WebUI**, **VS Code Continue**, **Cline**, and **Roo Code**.

### Discovery Admin API (`/admin/discovery/router/*`)
* `GET /admin/discovery/router/status` — Live snapshot (config, KPI counters, history, categories, presets, discovered model telemetry).
* `GET /admin/discovery/router/config` / `POST /admin/discovery/router/config` — Read or hot-update router configuration (persisted in `ROUTER_CONFIG_FILE=/data/sarrera_router_config.json`).
* `POST /admin/discovery/router/preset` — Apply a 1-click preset (`balanced_enterprise`, `quality_max`, `cost_saver_vram`, `load_balance_pure`).
* `POST /admin/discovery/router/test` — Dry-run simulator returning the selected model, full candidate scoring breakdown, SSE banner preview, and HTTP headers.
* `POST /admin/discovery/router/clear` — Clear decision history (and optionally reset KPI counters with `reset_counters: true`).
