# User Manual: From NVIDIA Run:ai (Kubernetes) to Sarrera Zero-K8s

> [!NOTE] **Available since v1.17.0.**

This manual is written for **AI engineers, data scientists, MLOps practitioners, and researchers** who already use **NVIDIA Run:ai** (and `kubectl`) on Kubernetes and want to run the exact same day-to-day workflows on **Sarrera's Zero-Kubernetes AI Workloads platform**.

- **Technical specification:** [SPEC-006](../../spec/SPEC-workloads-engine.md)
- **Operations overview:** [AI Workloads & Workbench](../infrastructure/workloads-workbench.md)
- **Walkthrough video (`1440×810`, narrated):** [Watch on YouTube](https://youtu.be/t3uKZRtHU9U) · [Local MP4](../../assets/videos/sarrera-v1.17-runai-zero-k8s-guide.mp4)

---

## 1. Mental Model: Run:ai on Kubernetes → Sarrera Zero-K8s

If you know Run:ai, you already know 90% of Sarrera AI Workbench. The **user workflow** (Projects, Assets, Templates, Workspaces, Training, Inference, CLI) stays the same—only the orchestration layer underneath changes from Kubernetes (`kube-scheduler` / KAI Scheduler) to hardened Docker containers managed by `ai-workloads` (`:8005`) and per-node `worker-agent` (`:8006`) daemons.

| Run:ai on Kubernetes | Sarrera Zero-K8s (`v1.17.0+`) | Key Difference for the User |
| :--- | :--- | :--- |
| `K8s Namespace` + `queues.scheduling.run.ai` | **Project** (`proj-ai-research`, `proj-ml-ops`, …) | Same `Deserved / Limit / Over-Quota Weight` quota model; no YAML manifests or namespaces to manage. |
| `Pod` / `Deployment` / `Job` | Hardened Docker container on `worker-agent` | Isolated on `sarrera-user-workloads` network with `no-new-privileges`, `cap-drop=ALL`, `PidsLimit=512`, CPU/RAM caps. |
| `Ingress` / `--external-url` | `/ws/<workload_id>/*` HTTP + WebSocket proxy | Protected automatically by Caddy + `ai-auth` SSO and owner/project/admin RBAC (`403` for unauthorized users). |
| `PVC` / NFS / S3 / `--git-sync` | **Data Sources** (`volume`, `minio`, `git`, `nfs`) | Persistent project volume mounted at `/workspace` survives `pause`/`resume`. MinIO S3 (`s3://sarrera-datasets`) is built in. |
| `Environment` / `Compute Resource` / `Template` | **Environment** / **Compute Profile** / **Template** | 1-to-1 conceptual match. Launch in 1 click from the Web UI or pass `--template <id>` to the CLI. |
| `KServe` / `NVIDIA NIM` / `vLLM` | **Inference Workload** | **Automatically registered into LiteLLM Gateway** (`/model/new`)—inherits Guardrails DLP, Smart Router, RBAC, and Langfuse traces out of the box. |
| `KAI Scheduler` + `HAMi` / `MIG` / `MPS` | Sarrera Fair-Share Scheduler + GPU modes | Supports `cpu_only`, `exclusive`, `mig`, `mps_soft_fraction`, and **`EMULATED_GPUS`** for GPU-less testing. |
| `runai` CLI + `kubectl logs` / `describe` | `sarrera` CLI (`cli/sarrera_cli.py`) + UI Logs & Events | Zero external dependencies (Python stdlib). No kubeconfig required. |
| SaaS / Self-hosted Run:ai UI | **AI Workbench** (`/my-portal`) & **Admin Workloads** (`/workloads`) | Unified with chat (Open WebUI), audit (Langfuse), API keys, and compliance portals. |

---

## 2. Day-1 Setup (Web UI & CLI)

### 2.1 Accessing the Web UI
- **Researchers / Developers:** Sign in at `https://<your-sarrera-domain>/#/login` and open **`/my-portal`**. Scroll to the **AI Workbench** card to launch templates, open running workspaces, pause/resume, or inspect logs.
- **Administrators:** Open **AI Workbench** (`/workloads`) from the sidebar with 4 tabs:
  - **Workloads & Jobs** (`?tab=workloads`)
  - **Projects & Quotas** (`?tab=projects`)
  - **Templates & Assets** (`?tab=assets`)
  - **Worker GPUs & Emulation** (`?tab=gpus`)

### 2.2 Authenticating the `sarrera` CLI
In Run:ai you ran `runai login` against an OIDC endpoint. In Sarrera, authenticate using a **Service Account token** (`sarrera_sa_...`, issued by an admin in **Users → Service Accounts**) or your platform API key:

```bash
# Equivalent to: runai login
python3 cli/sarrera_cli.py login \
  --url https://sarrera.local \
  --token sarrera_sa_xxxxxxxxxxxxxxxxxxxx \
  --insecure   # omit when using a trusted corporate TLS certificate
```

Credentials are saved to `~/.sarrera/config.json` (`0600`). You can also override per command with `SARRERA_URL`, `SARRERA_API_TOKEN`, and `SARRERA_INSECURE=1` (or flags `--url`, `--token`, `--insecure`).

### 2.3 Discovering Available Resources
```bash
# Check overall cluster status (GPUs, VRAM, active workloads, projects)
python3 cli/sarrera_cli.py status

# Inspect live GPUs per worker node (real nvidia-smi or EMULATED)
python3 cli/sarrera_cli.py gpu status

# List projects and Deserved / Limit / Allocated quotas
python3 cli/sarrera_cli.py project list

# List 1-click templates
python3 cli/sarrera_cli.py template list
```

**Built-in default projects:**
| Project ID | Pool | Deserved GPUs | Limit GPUs | Over-Quota Weight |
| :--- | :--- | :---: | :---: | :---: |
| `proj-ai-research` | `pool-gpu-premium` | `1.0` | `2.0` | `2.0` |
| `proj-ml-ops` | `pool-gpu-premium` | `1.0` | `2.0` | `1.0` |
| `proj-sandbox` | `pool-cpu` | `0.0` | `0.0` | `1.0` |

**Built-in 1-click templates:**
| Template ID | Type | Runtime / Notes | Default Compute |
| :--- | :--- | :--- | :--- |
| `tpl-quick-lab` | `workspace` | Self-contained browser Python Lab (`<2s` startup, displays assigned GPU/VRAM & emulation badge) | `0.5 GPU · 12 GB` |
| `tpl-jupyter-gpu` | `workspace` | Standard JupyterLab (`quay.io/jupyter/minimal-notebook:latest`) with `--ServerApp.base_url=/ws/<id>` | `0.5 GPU · 12 GB` |
| `tpl-vscode-gpu` | `workspace` | Browser VS Code (`codercom/code-server:latest`) mounted at `/workspace` | `0.5 GPU · 12 GB` |
| `tpl-train-lora` | `training` | Checkpoint-aware training runtime with `SIGTERM` handler (preemptible) | `1.0 GPU · 24 GB` |
| `tpl-inference-fast` | `inference` | Fast OpenAI-compatible server for instant LiteLLM Gateway integration tests | `0.5 GPU · 12 GB` |
| `tpl-inference-vllm` | `inference` | Production `vllm/vllm-openai:latest` serving container for physical GPU nodes | `1.0 GPU · 24 GB` |

---

## 3. Side-by-Side Cookbook: Run:ai on K8s → Sarrera Zero-K8s

### 3.1 Interactive Workspaces (JupyterLab, VS Code, Quick Lab)

**In Run:ai (Kubernetes):**
```bash
runai workspace submit my-lab -p ai-research \
  -i jupyter/scipy-notebook -g 0.5 \
  --external-url container=8888
runai workspace list
runai workspace logs my-lab
runai workspace delete my-lab
```

**In Sarrera (Zero-K8s):**
```bash
# Launch from a 1-click template (or pass --env / --image / --compute / --gpu / --vram / --git)
python3 cli/sarrera_cli.py workspace submit my-lab \
  -p proj-ai-research \
  --template tpl-quick-lab \
  --gpu 0.5 \
  --idle-timeout 30

# List workspaces and get the authenticated browser URL
python3 cli/sarrera_cli.py workspace list
python3 cli/sarrera_cli.py workspace open <workload_id>
# -> https://sarrera.local/ws/<workload_id>/

# Inspect container stdout/stderr logs
python3 cli/sarrera_cli.py workspace logs <workload_id> --tail 100

# Pause to release GPU/VRAM while keeping your /workspace volume intact
python3 cli/sarrera_cli.py workspace pause <workload_id>

# Resume (re-queues onto any available node in the project pool)
python3 cli/sarrera_cli.py workspace resume <workload_id>

# Delete container and persistent volume
python3 cli/sarrera_cli.py workspace delete <workload_id>
```

> [!TIP]
> **In the Web UI:** Click **New Workload** (or any template chip) in `/my-portal` or `/workloads`. Once status turns **`RUNNING`**, click **Open** to launch `/ws/<id>/` in a new tab—no separate token or port-forward needed.

> [!IMPORTANT]
> **Idle Auto-Pause:** Workspaces default to `idle_timeout_min: 30`. If no HTTP/WebSocket traffic hits `/ws/<id>/` for 30 minutes, the scheduler stops the container, keeps your `/workspace` volume intact, frees the GPU, and sets status to `PAUSED` (`idle_auto_pause_30m`). Click **Resume** anytime to continue.

---

### 3.2 Batch Training Jobs & Preemption (`SIGTERM` Checkpointing)

**In Run:ai (Kubernetes):**
```bash
runai training submit train-lora -p ml-ops \
  -i pytorch/pytorch:latest -g 1 \
  -- python train.py --epochs 10
```

**In Sarrera (Zero-K8s):**
```bash
# Built-in checkpoint-aware demo job
python3 cli/sarrera_cli.py training submit train-demo \
  -p proj-ml-ops \
  --template tpl-train-lora \
  --gpu 1

# Or custom image + command after `--`
python3 cli/sarrera_cli.py training submit train-custom \
  -p proj-ml-ops \
  -i python:3.12-alpine \
  --gpu 1 \
  -- python3 train.py --epochs 10

python3 cli/sarrera_cli.py training list
python3 cli/sarrera_cli.py training logs <workload_id>
python3 cli/sarrera_cli.py training stop <workload_id>
python3 cli/sarrera_cli.py training delete <workload_id>
```

**How Fair-Share & Preemption work in Sarrera:**
1. Workloads in `QUEUED` are sorted by:
   - **Starved project first** (`allocated_gpus < deserved_gpus`)
   - **Type priority** (`workspace` > `inference` > `training`)
   - **Over-quota weighted ratio** (`allocated_gpus / over_quota_weight`)
   - **FIFO** (`created_at`)
2. If your project is **borrowing** above its `deserved_gpus` quota with a preemptible `training` job and another project becomes **STARVED** within its deserved quota, Sarrera sends **`SIGTERM`** with a **15-second grace period**, increments `preemption_count`, and re-queues your job automatically.
3. **Prepare your training scripts for preemption** by trapping `SIGTERM` and saving a checkpoint to `/workspace`:

```python
import signal, sys

def save_and_exit(signum, frame):
    torch.save(model.state_dict(), "/workspace/checkpoint.pt")
    sys.exit(0)

signal.signal(signal.SIGTERM, save_and_exit)
```

Workspaces are **non-preemptible** by default (`preemptible: false`) so active interactive sessions are not interrupted.

---

### 3.3 Self-Service Inference (Auto-Published to LiteLLM Gateway)

**In Run:ai (Kubernetes):**
```bash
runai inference submit my-llm -p ml-ops \
  -i vllm/vllm-openai:latest -g 1 \
  --serving-port port=8000,service-port=80
# Then separately configure Ingress, API gateway, auth, DLP, and tracing.
```

**In Sarrera (Zero-K8s):**
```bash
# Instant emulated OpenAI endpoint (boots in <2s, ideal for testing)
python3 cli/sarrera_cli.py inference submit my-llm \
  -p proj-ml-ops \
  --template tpl-inference-fast \
  --model-alias my-ft-model \
  --gpu 0.5

# Production vLLM on physical NVIDIA GPUs
python3 cli/sarrera_cli.py inference submit my-vllm \
  -p proj-ml-ops \
  --template tpl-inference-vllm \
  --model-alias qwen-ft-32b \
  --port 8000 \
  --gpu 1
```

As soon as the container reaches **`RUNNING`**, Sarrera automatically calls LiteLLM `/model/new` to register `--model-alias` (`openai/<alias>`). Your new model **immediately inherits**:
- Unified `/v1/chat/completions` endpoint for **VS Code (Continue / Cline / Roo Code)** and **Open WebUI**
- **Pre-inference Guardrails & Prompt DLP**
- **Smart Model Router** & **QoS priority queues**
- **Langfuse** token/latency auditing

Consume your newly deployed model like any other Sarrera model:
```bash
curl -k https://sarrera.local/v1/chat/completions \
  -H "Authorization: Bearer $SARRERA_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "my-ft-model",
    "messages": [{"role": "user", "content": "Hello from my custom endpoint!"}]
  }'
```

When you `pause`, `stop`, or `delete` the inference workload, Sarrera automatically cleans up the route in LiteLLM via `/model/delete`.

---

## 4. Testing Without Physical GPUs (GPU Emulation)

If your development machine or test cluster has no NVIDIA hardware, Sarrera's `worker-agent` supports **`EMULATED_GPUS`** with syntax `<count>x<model>:<vram_gb>GB:<mps|exclusive|mig>`:

```bash
EMULATED_GPUS=2xRTX4090:24GB:mps     # Two 24 GB GPUs with fractional bin-packing
EMULATED_GPUS=1xA100:80GB:mig        # One 80 GB MIG-capable GPU
EMULATED_GPUS=1xL4:16GB:exclusive    # One 16 GB exclusive GPU
```

- Workloads launched on emulated GPUs display an **`EMULATED GPU`** badge in the UI and `*` next to VRAM in `sarrera ... list`.
- Inside the container, Sarrera injects `SARRERA_GPU_EMULATED=true`, `SARRERA_ASSIGNED_GPUS`, `SARRERA_GPU_FRACTION`, `SARRERA_VRAM_LIMIT_MB`, `VLLM_GPU_MEMORY_UTILIZATION`, and `PYTORCH_CUDA_ALLOC_CONF`.
- All scheduling behaviors—**fractional bin-packing (`0.5 + 0.5`), `waiting_for_gpu_capacity`, preemption, VRAM allocation, and reclamation on `pause`/`stop`**—work identically to physical GPUs.
- **Moving to real NVIDIA GPUs:** Simply unset `EMULATED_GPUS` on the worker host (with NVIDIA Container Toolkit installed); `worker-agent` automatically switches to `nvidia-smi` and attaches real Docker `DeviceRequests`.

---

## 5. What Changes Without Kubernetes (Clear Expectations)

| Capability | Status in Sarrera Zero-K8s | Notes |
| :--- | :---: | :--- |
| Workspaces (`Lab`, `JupyterLab`, `VS Code`), Pause/Resume, Auto-Pause | ✅ Full | Persistent `/workspace` volume + `/ws/<id>/` HTTP+WS SSO proxy |
| Single-node Training (1 or N GPUs on one host) + Preemption | ✅ Full | Graceful `SIGTERM` checkpointing + automatic re-queue |
| Self-Service Inference + Auto-LiteLLM registration | ✅ Full | Adds DLP, Smart Router, and Langfuse out of the box |
| Exclusive GPU & Hardware MIG | ✅ Full | Direct Docker `DeviceIDs` assignment |
| Fractional GPU Sharing | ⚠️ Soft | Scheduler bin-packing + MPS + framework env caps (`VLLM_GPU_MEMORY_UTILIZATION`, `PYTORCH_CUDA_ALLOC_CONF`). Without a CUDA interceptor (`HAMi-core`), non-cooperative scripts can still OOM a shared GPU. |
| Multi-node Distributed Gang Scheduling (`PodGroups`) & NVLink TAS | ❌ Not included | Requires Kubernetes (`KAI Scheduler`) |
| Horizontal Multi-Replica Autoscaling (Knative / scale-to-zero) | ❌ Not included | Replaced by Workspace Idle Auto-Pause |

---

## 6. End-User Troubleshooting

| Status / Reason | What It Means | What to Do |
| :--- | :--- | :--- |
| `QUEUED` · `waiting_for_gpu_capacity (0.50 GPU / 12.0 GB)` | All compatible GPUs in the pool are currently full (or only `exclusive` GPUs remain free). | Pause an idle workspace, request a smaller fraction (`0.25 GPU`), use `comp-cpu-small`, or wait for a borrowing job to finish/be preempted. |
| `QUEUED` · `waiting_project_limit (X/Y GPUs)` | Your project reached its hard `limit_gpus` ceiling even if cluster GPUs are idle. | Stop/pause another workload in your project, or ask an admin to raise `limit_gpus` in **AI Workbench → Projects & Quotas**. |
| `QUEUED` · `no_reachable_worker_in_<pool>` | No online `worker-agent` is currently assigned to your target pool. | Check `sarrera gpu status` or ask an admin to verify the worker node and pool assignment. |
| `QUEUED` · `preempted_for_starved_project_<id>` | Your borrowing `training` job was gracefully stopped (`SIGTERM`) because another project needed its guaranteed `deserved_gpus`. | Normal Fair-Share behavior. Your job stays in the queue and auto-restarts once capacity frees up; resume from `/workspace/checkpoint.pt`. |
| `PAUSED` · `idle_auto_pause_30m` | Your interactive workspace had no browser/WS activity for 30 minutes and was auto-paused to save GPU capacity. | Click **Resume** (or run `sarrera workspace resume <id>`). Your files in `/workspace` are preserved. |
| `HTTP 403` on `/ws/<id>/` | You are neither the workload owner, a member of the project's group, nor an admin (or your user lacks the `workloads` portal permission). | Ask an admin to grant the `workloads` portal in RBAC or add you to the owning project's group. |
| `HTTP 409` on `/ws/<id>/` | You opened the URL while the workspace is `QUEUED`, `PAUSED`, or `STOPPED`. | Wait until status is **`RUNNING`** (or click **Resume** first). |
| `FAILED` · `launch_error: ...` | Docker failed to pull the image or start the container on the assigned worker. | Open **Logs & Lifecycle Events** (`sarrera workspace logs <id>`), verify the image name is permitted by policy and reachable from the worker. |
