---
title: "NVIDIA Run:ai Without Kubernetes: Zero-K8s AI Workspaces, Fair-Share Preemption & GPU Emulation in Sarrera v1.17"
published: true
description: "How we built a zero-Kubernetes Run:ai-style researcher experience on Docker Engine & Python stdlib: interactive Workspaces with SSO & auto-pause, preemptible Training, Inference auto-published to LiteLLM, a stdlib CLI, and EMULATED_GPUS."
tags: ai, docker, mlops, opensource
canonical_url: https://github.com/Sarrera/sarrera/blob/main/docs/clients/runai-k8s-to-sarrera-guide.md
cover_image: https://raw.githubusercontent.com/Sarrera/sarrera/main/assets/cover-devto-zero-k8s-workloads.jpg
---

In **[Sarrera v1.16](https://github.com/Sarrera/sarrera)**, we borrowed the highest-leverage *Control Plane* ideas from **NVIDIA Run:ai**—Node Pools, `Deserved / Limit / Over-Quota` quotas, Idle VRAM analytics, 3-layer policies, and a read-only MCP server—and dropped them into a lightweight Docker Compose inference hub.

That immediately raised the next obvious question from teams running self-hosted AI:

> **Can a researcher or ML engineer actually *use* Sarrera like Run:ai—launching interactive Workspaces, batch Training jobs, and self-service Inference endpoints—without ever installing Kubernetes?**

With **Sarrera v1.17.0**, the answer is **yes**.

And even better: if you don't have a spare H100 or RTX 4090 sitting under your desk right now, **first-class GPU Emulation (`EMULATED_GPUS`)** lets you test fractional bin-packing, VRAM reclamation, and fair-share preemption end-to-end on macOS or Multipass today.

{% youtube t3uKZRtHU9U %}

*Prefer reading side-by-side? Check out the [Run:ai (Kubernetes) → Sarrera Zero-K8s User Manual](https://github.com/Sarrera/sarrera/blob/main/docs/clients/runai-k8s-to-sarrera-guide.md).*

---

## 🧠 Mental Model: Run:ai on Kubernetes → Sarrera Zero-K8s

If you've used NVIDIA Run:ai, you already know 90% of Sarrera AI Workbench. Only the orchestration layer underneath changes—from `kube-scheduler` / KAI Scheduler to hardened Docker containers driven by Python standard library microservices:

| Run:ai on Kubernetes | Sarrera Zero-K8s (`v1.17.0`) | What Changes for the User |
| :--- | :--- | :--- |
| `K8s Namespace` + `queues.scheduling.run.ai` | **Project** (`proj-ai-research`, `proj-ml-ops`) | Same `Deserved / Limit / Over-Quota Weight` quotas; zero YAML manifests. |
| `Pod` / `Deployment` / `Job` | Hardened Docker container on `worker-agent` | Isolated `sarrera-user-workloads` network (`no-new-privileges`, `cap-drop=ALL`, `PidsLimit=512`). |
| `Ingress` / `--external-url` | `/ws/<workload_id>/*` HTTP + WebSocket proxy | Protected automatically by Caddy + `ai-auth` SSO and owner/project RBAC. |
| `PVC` / NFS / S3 / `--git-sync` | **Data Sources** (`volume`, `minio`, `git`, `nfs`) | Persistent `/workspace` survives `pause` / `resume`. MinIO S3 is built in. |
| `KServe` / `NVIDIA NIM` | **Inference Workload** → LiteLLM | Auto-registered via `/model/new`—inherits DLP, Smart Router & Langfuse out of the box. |
| `KAI Scheduler` + `HAMi` / `MIG` | Fair-Share Scheduler + GPU modes | `cpu_only`, `exclusive`, `mig`, `mps_soft_fraction`, and **`EMULATED_GPUS`**. |
| `runai` CLI + `kubectl logs` | `cli/sarrera_cli.py` + UI Logs & Events | Zero external dependencies (Python 3.9+ stdlib), no kubeconfig required. |

---

## 🏗️ Architecture: Zero-K8s, Zero-External-Deps, Zero-Bypass

```text
  [ Portal Web: AI Workbench / Admin ]      [ CLI: `sarrera` (stdlib) ]
                   │                                     │
                   └──────────────────┬──────────────────┘
                                      ▼
                     ┌────────────────────────────────┐
                     │ Caddy (:443) + ai-auth (:8002) │
                     │  /admin/workloads/* (REST API) │
                     │  /ws/<id>/* (HTTP + WS Proxy)  │
                     └────────────────┬───────────────┘
                                      │ Trusted X-User-Email / Role / Groups
                                      ▼
                     ┌────────────────────────────────┐
                     │ ai-workloads (:8005, non-root) │◄──► ai-discovery (Pools & Policies)
                     │  • SQLite WAL (/data)          │◄──► litellm (Inference Bridge)
                     │  • Fair-Share Scheduler (5s)   │◄──► ai-auth (RBAC & SIEM SHA-256)
                     │  • HTTP/WebSocket Proxy (/ws/) │◄──► MinIO S3 (Datasets)
                     └────────┬───────────────┬───────┘
                              │ Bearer HMAC   │ Bearer HMAC
              ┌───────────────▼──┐         ┌──▼───────────────┐
              │ sarrera-node-2   │         │ sarrera-node-3   │
              │ worker-agent:8006│         │ worker-agent:8006│
              │ • AF_UNIX Docker │         │ • AF_UNIX Docker │
              │ • nvidia-smi or  │         │ • nvidia-smi or  │
              │   EMULATED_GPUS  │         │   EMULATED_GPUS  │
              └──────────────────┘         └──────────────────┘
```

Every piece uses **Python standard library only**—no `docker-py`, no Celery, no Redis, no etcd, no Helm.

---

## 🔧 Deep Dive Into the 5 Pillars

### 1. Security-First `worker-agent` (`AF_UNIX` Only)
Exposing the Docker daemon over TCP is an instant non-starter in regulated environments (NIS2, DORA, ENS ALTA). Instead, `services/worker-agent` (`:8006`) talks **exclusively over local `AF_UNIX`** (`/var/run/docker.sock`) using a tiny custom `http.client.HTTPConnection` subclass, authenticated by `Authorization: Bearer <WORKER_AGENT_TOKEN>` (`hmac.compare_digest`).

Every launched user container is forcefully hardened:
- `SecurityOpt: ["no-new-privileges:true"]`
- `CapDrop: ["ALL"]`
- `PidsLimit: 512`, explicit `Memory` and `NanoCpus`
- Isolated Docker network `sarrera-user-workloads` (no access to Postgres, `ai-auth`, or LiteLLM master keys)
- Mandatory `sarrera.managed=true` labels and optional `ALLOWED_IMAGE_PREFIXES` allowlist

> **Real-world lesson from Docker 29:** Our first live E2E launch on Multipass failed with `client version 1.43 is too old. Minimum supported API version is 1.44`. Switching `docker_unix.py` to unversioned paths (`API_PREFIX = ""`) made it talk cleanly to whatever daemon version the worker runs.

### 2. Interactive Workspaces + Pause/Resume + Idle Auto-Pause
Researchers can launch **Quick Python Lab** (self-contained, `<2s` startup on `python:3.12-alpine`), **JupyterLab**, or **VS Code Web (`code-server`)** in 1 click from `/my-portal` or from the CLI:

```bash
python3 cli/sarrera_cli.py workspace submit my-lab \
  -p proj-ai-research \
  --template tpl-quick-lab \
  --gpu 0.5 \
  --idle-timeout 30

python3 cli/sarrera_cli.py workspace open <workload_id>
# -> https://sarrera.local/ws/<workload_id>/
```

Behind Caddy's `forward_auth auth:8002`, `ai-workloads` verifies that the authenticated user is the **owner**, a member of the **project group**, or an **admin** (returning `403` otherwise), and handles both regular HTTP and raw bidirectional TCP **`Upgrade: websocket`** tunneling via `select.select`—so Jupyter kernels and VS Code terminals work natively.

When a user clicks **Pause** (or after 30 minutes of inactivity), the container stops, the `/workspace` volume stays intact, and GPU VRAM immediately returns to the pool.

### 3. Fair-Share Scheduler & Graceful Preemption (`SIGTERM`)
Every 5 seconds, the scheduler reconciles worker state and orders `QUEUED` workloads by:
1. **Starved project first** (`allocated_gpus < deserved_gpus`)
2. **Workload type priority** (`workspace` > `inference` > `training`)
3. **Over-quota weighted ratio** (`allocated_gpus / over_quota_weight`)
4. **FIFO** (`created_at`)

If a borrowing `training` job is occupying GPUs above its project's `deserved_gpus` and another project becomes **`STARVED`**, Sarrera sends **`SIGTERM`** with a 15-second grace period, increments `preemption_count`, and re-queues the job automatically. Preparing a PyTorch job takes 5 lines:

```python
import signal, sys, torch

def save_and_exit(signum, frame):
    torch.save(model.state_dict(), "/workspace/checkpoint.pt")
    sys.exit(0)

signal.signal(signal.SIGTERM, save_and_exit)
```

Workspaces default to `preemptible: false` so active interactive sessions aren't kicked mid-experiment.

### 4. Self-Service Inference → Automatic LiteLLM Gateway Bridge
In Kubernetes, standing up `vLLM` is only half the battle—you still need Ingress, auth, DLP, rate limits, and tracing.

In Sarrera v1.17, deploying an `inference` workload automatically calls LiteLLM's `/model/new` as soon as the container hits `RUNNING`:

```bash
python3 cli/sarrera_cli.py inference submit my-llm \
  -p proj-ml-ops \
  --template tpl-inference-fast \
  --model-alias my-ft-model \
  --gpu 0.5
```

Instantly, `my-ft-model` is consumable from **cURL**, **Open WebUI**, and **VS Code (Continue / Cline / Roo Code)**—inheriting **Guardrails DLP**, **Smart Model Router**, **QoS queues**, and **Langfuse** tracing automatically. Stopping or deleting the workload removes the route via `/model/delete`.

### 5. First-Class GPU Emulation (`EMULATED_GPUS`)
Don't have physical GPUs on your laptop or test VMs? Set one env var on each `worker-agent`:

```bash
# sarrera-node-2: two 24 GB RTX 4090s supporting fractional MPS packing
EMULATED_GPUS=2xRTX4090:24GB:mps

# sarrera-node-3: one 16 GB L4 in exclusive mode
EMULATED_GPUS=1xL4:16GB:exclusive
```

`worker-agent` tracks live VRAM used/free and fraction allocation directly from running container labels. Here are the **real numbers from our live 3-node Multipass E2E run**:
- `sarrera-node-2` (`2× RTX4090 MPS emu`) + `sarrera-node-3` (`1× L4 excl emu`) → **`64.0 GB` total emulated VRAM**
- Launch `tpl-quick-lab` (`0.5 GPU`) → `RUNNING sarrera-node-2:32768`, VRAM jumps **`0.0 → 12.0 / 64.0 GB`**
- `GET /ws/<id>/api/info` via Caddy → `200 OK` (`emulated_gpu: true`, `vram_limit_mb: 12288`)
- `POST /pause` → VRAM drops cleanly back **`12.0 → 0.0 GB`**
- Launch `tpl-inference-fast` → `RUNNING sarrera-node-2:32769`, **LiteLLM model ID registered**, deleted cleanly on teardown

When you deploy onto physical NVIDIA servers, just unset `EMULATED_GPUS`—`worker-agent` flips to `nvidia-smi` and attaches real Docker `DeviceRequests`.

---

## ⚖️ Honest Zero-K8s Trade-Offs

Staying Kubernetes-free is a deliberate engineering trade-off. Here's exactly what you get—and what you consciously skip:

| Capability | Sarrera v1.17 (Zero-K8s) |
| :--- | :---: |
| Workspaces (`Lab`, `JupyterLab`, `VS Code`) + Pause/Resume + Auto-Pause | ✅ Full |
| Single-node Training (1 or N GPUs on one host) + `SIGTERM` Preemption | ✅ Full |
| Self-Service Inference auto-published to LiteLLM + DLP + Langfuse | ✅ Full |
| Exclusive GPU & Hardware MIG isolation | ✅ Full |
| Fractional GPU sharing | ⚠️ Soft (scheduler accounting + MPS + env caps; no `HAMi-core` CUDA interceptor) |
| Multi-node Gang Scheduling (`PodGroups`) & NVLink TAS | ❌ Requires Kubernetes (`KAI Scheduler`) |
| Knative horizontal multi-replica autoscaling | ❌ Replaced by Idle Auto-Pause |

---

## 🚀 Try It & Explore

- **GitHub (`v1.17.0`):** https://github.com/Sarrera/sarrera
- **Run:ai (K8s) → Sarrera User Manual:** https://github.com/Sarrera/sarrera/blob/main/docs/clients/runai-k8s-to-sarrera-guide.md
- **Technical Spec (`SPEC-006`):** https://github.com/Sarrera/sarrera/blob/main/spec/SPEC-workloads-engine.md
- **Multi-arch Docker Hub Images (`linux/amd64` + `linux/arm64`):** https://hub.docker.com/u/cloudresources (`:1.17.0` & `:latest`)
- **YouTube Walkthrough:** https://youtu.be/t3uKZRtHU9U
- **69-sec Instagram Reel:** https://www.instagram.com/mario.ezquerro/reel/DhNPZ16sFG-/

What's the biggest pain point you've hit running shared GPUs for your team—with or without Kubernetes? Let's talk in the comments!
