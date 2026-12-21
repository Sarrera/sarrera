# SPEC-006: Zero-K8s AI Workloads Engine, GPU Emulation, AI Workbench & CLI

> [!NOTE] **Available since v1.17.0.**

## 1. Objective & Design Philosophy
This specification defines Sarrera's **Zero-Kubernetes** Run:ai-style AI Workloads platform (`v1.17.0`). It delivers the core NVIDIA Run:ai user experience—**Projects & Quotas, reusable Assets (`Environments`, `Compute Profiles`, `Data Sources`, `Templates`), interactive `Workspaces` with Pause/Resume, batch `Training` jobs with Fair-Share & Preemption, self-service `Inference` endpoints auto-registered in LiteLLM, and a `sarrera` CLI**—running natively on **Docker Engine + Python stdlib** with zero Kubernetes dependency.

It also provides **first-class GPU Emulation (`EMULATED_GPUS`)** so every scheduling, fractional VRAM bin-packing, MIG/MPS mode, preemption, idle auto-pause, and interactive workspace workflow can be validated end-to-end on macOS / Multipass clusters without physical NVIDIA GPUs.

## 2. Architecture Topology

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
                                      │ Trusted X-User-Email / Name / Role / Groups
                                      ▼
                     ┌────────────────────────────────┐
                     │ ai-workloads (:8005, non-root) │◄──► ai-discovery (:8001) Pools & Policies
                     │  • SQLite WAL (/data)          │◄──► litellm (:4000) Inference Bridge
                     │  • Fair-Share Scheduler (5s)   │◄──► ai-auth (:8002) RBAC & SIEM SHA-256
                     │  • HTTP/WebSocket Proxy (/ws/) │◄──► MinIO S3 (Datasets / Checkpoints)
                     └────────┬───────────────┬───────┘
                              │ Bearer HMAC   │ Bearer HMAC
              ┌───────────────▼──┐         ┌──▼───────────────┐
              │ sarrera-node-2   │         │ sarrera-node-3   │
              │ worker-agent:8006│         │ worker-agent:8006│
              │ • AF_UNIX Docker │         │ • AF_UNIX Docker │
              │ • nvidia-smi or  │         │ • nvidia-smi or  │
              │   EMULATED_GPUS  │         │   EMULATED_GPUS  │
              │ • Isolated net:  │         │ • Isolated net:  │
              │   sarrera-user-  │         │   sarrera-user-  │
              │   workloads      │         │   workloads      │
              └──────────────────┘         └──────────────────┘
```

## 3. Data Model (SQLite WAL — `/data/sarrera_workloads.db`)

| Table | Purpose | Key Columns |
|---|---|---|
| `projects` | Organizational quota boundary linked to `ai-auth` groups | `id`, `name`, `department`, `group_id`, `pool_id`, `deserved_gpus`, `limit_gpus`, `deserved_vram_gb`, `limit_vram_gb`, `over_quota_weight` |
| `environments` | Approved container runtime definitions | `id`, `name`, `kind` (`workspace`/`training`/`inference`), `image`, `port`, `preserve_base_path`, `command_json`, `env_json`, `is_builtin` |
| `compute_profiles` | GPU/VRAM/CPU/RAM resource slices | `id`, `name`, `pool_id`, `gpu_fraction`, `vram_gb`, `cpu_cores`, `ram_gb`, `sharing_mode` (`cpu_only`/`exclusive`/`mps_soft_fraction`/`mig`) |
| `data_sources` | Persistent volumes, MinIO S3, or Git repos | `id`, `name`, `kind` (`volume`/`minio`/`git`), `uri`, `mount_path`, `read_only`, `project_id` |
| `templates` | 1-click bundles combining Environment + Compute + Data | `id`, `name`, `kind`, `environment_id`, `compute_profile_id`, `data_source_ids_json`, `default_idle_timeout_min` |
| `workloads` | Runtime instances (`workspace`, `training`, `inference`) | `id`, `name`, `kind`, `project_id`, `owner`, `group_id`, `status`, `status_reason`, `node_name`, `worker_url`, `container_id`, `host_port`, `assigned_gpus_json`, `gpu_fraction`, `vram_gb`, `preemptible`, `preemption_count`, `idle_timeout_min`, `model_alias`, `litellm_model_id`, `last_activity_at` |
| `workload_events` | Append-only lifecycle audit trail | `id`, `workload_id`, `event_type`, `message`, `actor`, `details_json`, `created_at` |

## 4. GPU Operating Modes & Emulation (`EMULATED_GPUS`)

`worker-agent` supports four GPU modes:
- **`cpu_only`**: No GPU attached (`gpu_fraction == 0`).
- **`exclusive`**: Full physical or emulated GPU dedicated to one container.
- **`mps_soft_fraction`**: Multiple fractional containers (`sum(fraction) <= 1.0` and `sum(vram_gb) <= vram_total_gb`) co-scheduled on a single GPU. On real NVIDIA hardware, coordinates with host MPS and sets `VLLM_GPU_MEMORY_UTILIZATION` / `PYTORCH_CUDA_ALLOC_CONF`.
- **`mig`**: Hardware Multi-Instance GPU slices on A100/H100/B200 (or simulated slice accounting in emulation mode).

**Emulation specification syntax (`EMULATED_GPUS` env var):**
Comma-separated entries of `<count>x<model>:<vram_gb>GB:<mode>`:
- Example 1: `EMULATED_GPUS=2xRTX4090:24GB:mps` → two virtual 24 GB GPUs supporting fractional MPS packing.
- Example 2: `EMULATED_GPUS=1xA100:80GB:mig` → one virtual 80 GB MIG-capable GPU.
- Example 3: `EMULATED_GPUS=1xL4:16GB:exclusive` → one virtual 16 GB exclusive GPU.
- Empty / unset on a host without `nvidia-smi` → `cpu_only` mode.

In emulation mode, `worker-agent` inspects running `sarrera.managed=true` container labels (`sarrera.gpu.ids`, `sarrera.gpu.vram_mb`, `sarrera.gpu.fraction`) to compute live `vram_used_mb`, `vram_free_mb`, `allocated_fraction`, and synthetic `utilization_pct`—so pausing/stopping/preempting containers immediately returns VRAM to the pool.

## 5. Scheduler Semantics (Fair-Share, Preemption, Auto-Pause & Inference Bridge)
Every reconciliation tick (default `5s`, also triggerable via `POST /scheduler/tick`):
1. **Telemetry & Reconciliation**: Polls every registered `worker-agent` (`/telemetry`), merges live Ollama loaded VRAM from `ai-discovery` (`/hosts`), and reconciles `RUNNING` workloads against actual container state (exited `training` jobs → `SUCCEEDED` or `FAILED`).
2. **Idle Auto-Pause**: `workspace` workloads with `now - last_activity_at >= idle_timeout_min * 60` are gracefully stopped (`SIGTERM`, volume preserved) and moved to `PAUSED`.
3. **Queue Ordering**:
   1. Starved project (`project_allocated < project_deserved`).
   2. Workload priority (`workspace` > `inference` > `training`).
   3. Over-quota weighted ratio (`allocated / over_quota_weight`).
   4. FIFO (`created_at`).
4. **Preemption**: When a `STARVED` workload cannot fit anywhere in its pool, the scheduler searches for lowest-priority `BORROWING` (`project_allocated > project_deserved`) `preemptible=true` workloads (typically `training`) whose eviction frees enough GPU/VRAM on that node, stops them with `SIGTERM` grace period (`checkpointing`), re-queues them (`status=QUEUED`, `preemption_count += 1`), and schedules the starved workload.
5. **Inference → LiteLLM Bridge**: When an `inference` workload enters `RUNNING` with a `model_alias`, `ai-workloads` calls `POST {LITELLM_HOST}/model/new` (`openai/<alias>`, `api_base: http://<worker_ip>:<host_port>/v1`). Stopping/deleting removes the route via `POST {LITELLM_HOST}/model/delete`.

## 6. Security Invariants
1. **No TCP Docker Socket**: `worker-agent` talks exclusively to local `/var/run/docker.sock` via `AF_UNIX`, protected by `Authorization: Bearer <WORKER_AGENT_TOKEN>` (`hmac.compare_digest`).
2. **Container Hardening**: Every launched user container enforces `SecurityOpt: ["no-new-privileges:true"]`, `CapDrop: ["ALL"]`, `PidsLimit: 512`, explicit `Memory` and `NanoCpus`, `sarrera.managed=true` labels, allowed-image prefix checks, and isolation on the `sarrera-user-workloads` Docker network (no access to `ai-postgres`, `ai-auth`, or `litellm` master keys).
3. **Non-Root Control Plane**: `services/workloads` runs as unprivileged `USER sarrera` (UID `10001`).
4. **Zero-Bypass RBAC Proxy**: Caddy strips client `X-User-*` headers before `forward_auth auth:8002` on `/admin/workloads/*` and `/ws/*`. `ai-workloads` verifies ownership/group membership/admin role before proxying HTTP or WebSocket traffic to `/ws/<workload_id>/*`.
5. **Zero External Dependencies**: `services/worker-agent`, `services/workloads`, and `cli/sarrera_cli.py` use Python 3.9+ stdlib only.
6. **SIEM Audit Chain**: Lifecycle transitions and RBAC denials emit best-effort events to `ai-auth`'s SHA-256 hash-chained SIEM log.

## 7. Zero-K8s Trade-Offs
- **Not included**: Multi-node distributed gang scheduling (`PodGroups`), NVLink Topology-Aware Scheduling, and Knative horizontal multi-replica autoscaling.
- **Soft VRAM capping for arbitrary scripts**: Without a CUDA runtime interceptor (`HAMi-core`/`libvgpu.so`), fractional GPU enforcement relies on scheduler accounting, MPS, and framework limits (`VLLM_GPU_MEMORY_UTILIZATION`, `PYTORCH_CUDA_ALLOC_CONF`). Hard hardware isolation is available via `exclusive` or `mig` modes.

## 8. Verification Gates
- Unit test suites: `services/worker-agent/test_worker_agent.py`, `services/workloads/test_workloads.py`, `cli/test_cli.py`, plus full regression tests for `auth`, `discovery`, `agents`, and `mcp`.
- `cd frontend && flutter analyze --no-fatal-infos` (0 errors) and `./scripts/build-portal.sh`.
- Live Multipass E2E test with emulated GPUs on `sarrera-node-2` and `sarrera-node-3`: launch workspace → proxy `/ws/<id>/` → verify VRAM accounting → pause → verify VRAM reclaimed → resume → delete; launch emulated inference → verify LiteLLM route registration → clean up.
