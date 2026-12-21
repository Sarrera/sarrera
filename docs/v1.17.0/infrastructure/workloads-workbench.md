# Zero-K8s AI Workloads, GPU Emulation & AI Workbench

> [!NOTE] **Available since v1.17.0.**

Sarrera v1.17.0 adds a **100% Zero-Kubernetes** Run:ai-style orchestration plane on top of Docker Engine, Python stdlib, Caddy SSO, and LiteLLM:

- **Workspaces** (interactive browser Python Lab, JupyterLab, VS Code `code-server`) with `/ws/<id>/` HTTP+WebSocket proxy, RBAC ownership verification, **Pause/Resume** (releases GPU while keeping persistent volume), and **idle auto-pause**.
- **Training jobs** (batch single-node, 1 or N GPUs on the same host) with Fair-Share queues, `Deserved / Limit / Over-Quota Weight` project quotas, and **preemption** (`SIGTERM` checkpoint grace period when a starved project needs its guaranteed quota).
- **Inference services** (Fast Emulated OpenAI server or production `vLLM`) with **automatic LiteLLM Gateway registration** (inheriting DLP guardrails, Smart Router, and Langfuse traces).
- **First-class GPU Emulation (`EMULATED_GPUS`)** for full end-to-end testing on CPU-only machines and Multipass clusters without physical NVIDIA hardware.
- **Run:ai-style CLI (`cli/sarrera_cli.py`)** authenticated with Sarrera Service Accounts (`sarrera_sa_...`).

---

## Architecture

- **`ai-workloads` (`services/workloads`, port `8005`, non-root `USER sarrera`)**: SQLite WAL state (`projects`, `environments`, `compute_profiles`, `data_sources`, `templates`, `workloads`, `workload_events`), Fair-Share scheduler, LiteLLM bridge, SIEM audit emitter, and HTTP/WebSocket proxy.
- **`worker-agent` (`services/worker-agent`, port `8006`)**: Runs on each worker node. Talks exclusively to local `/var/run/docker.sock` via `AF_UNIX` (never TCP), protected by `WORKER_AGENT_TOKEN` (`hmac.compare_digest`). Enforces `no-new-privileges`, `cap-drop=ALL`, `PidsLimit=512`, CPU/RAM limits, and the isolated `sarrera-user-workloads` Docker network.

## GPU Emulation Mode (`EMULATED_GPUS`)

Set `EMULATED_GPUS` on any `worker-agent` node to emulate physical GPUs without `nvidia-smi`:

```bash
EMULATED_GPUS=2xRTX4090:24GB:mps     # Two 24 GB GPUs with fractional MPS packing
EMULATED_GPUS=1xA100:80GB:mig        # One 80 GB MIG-capable GPU
EMULATED_GPUS=1xL4:16GB:exclusive    # One 16 GB exclusive GPU
```

As containers launch, pause, stop, or get preempted, `worker-agent` recalculates live `vram_used_mb`, `vram_free_mb`, `allocated_fraction`, and synthetic `utilization_pct` directly from running `sarrera.managed=true` container labels.

## CLI Quickstart (`sarrera`)

```bash
python3 cli/sarrera_cli.py login --url https://sarrera.local --token sarrera_sa_... --insecure
python3 cli/sarrera_cli.py gpu status
python3 cli/sarrera_cli.py project list
python3 cli/sarrera_cli.py template list

# Workspaces (1-click Quick Lab with live emulated GPU telemetry)
python3 cli/sarrera_cli.py workspace submit my-lab -p proj-ai-research --template tpl-quick-lab --gpu 0.5
python3 cli/sarrera_cli.py workspace list
python3 cli/sarrera_cli.py workspace pause <id>
python3 cli/sarrera_cli.py workspace resume <id>
python3 cli/sarrera_cli.py workspace logs <id>

# Training (preemptible, SIGTERM checkpoint handler)
python3 cli/sarrera_cli.py training submit train-demo -p proj-ml-ops --template tpl-train-lora --gpu 1

# Inference (auto-registered in LiteLLM Gateway)
python3 cli/sarrera_cli.py inference submit my-llm -p proj-ml-ops --template tpl-inference-fast --model-alias my-ft-model
```

## Zero-K8s Trade-Offs

- **Included**: Projects, quotas, templates, assets, interactive workspaces with pause/resume & auto-pause, single-node batch training with fair-share & preemption, self-service inference auto-published to LiteLLM, exclusive/MIG GPU allocation, soft fractional GPU sharing (scheduler accounting + MPS + framework VRAM env caps), CLI, and MCP tools.
- **Not included without Kubernetes**: Multi-node distributed gang scheduling (`PodGroups`), NVLink topology-aware placement, Knative horizontal autoscaling, and hard CUDA API interception (`HAMi-core`) for arbitrary non-cooperative scripts on shared GPUs.

See [SPEC-006](../../spec/SPEC-workloads-engine.md) for the complete technical specification, or the [Run:ai (K8s) to Sarrera User Manual](../clients/runai-k8s-to-sarrera-guide.md) for a side-by-side practitioner guide and walkthrough video.
