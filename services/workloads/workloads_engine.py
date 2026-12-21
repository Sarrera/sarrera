"""Sarrera Zero-K8s Workloads Engine (SQLite WAL persistence & domain logic).

Zero-dependency Python 3.9+ stdlib module powering Run:ai-style:
- Projects & hierarchical GPU/VRAM quotas (`deserved`, `limit`, `over_quota_weight`)
- Reusable Assets: Environments, Compute Profiles, Data Sources, Templates
- Workload lifecycle: Workspaces (pause/resume), Training (preemptible), Inference
- Built-in lightweight Python lab & emulated OpenAI inference scripts (base64)
  so end-to-end testing works on macOS/Multipass without multi-GB image pulls.
"""

from __future__ import annotations

import base64
import json
import os
import re
import secrets
import sqlite3
import threading
import time
from typing import Any, Dict, List, Optional, Tuple

VERSION = "1.17.0"
DEFAULT_DB_PATH = os.environ.get("WORKLOADS_DB_PATH", "/data/sarrera_workloads.db")

VALID_KINDS = ("workspace", "training", "inference")
VALID_STATUSES = (
    "QUEUED",
    "STARTING",
    "RUNNING",
    "PAUSED",
    "PREEMPTED",
    "STOPPED",
    "SUCCEEDED",
    "FAILED",
)
VALID_SHARING_MODES = ("cpu_only", "exclusive", "mps_soft_fraction", "mig")

# Self-contained interactive Python Lab HTTP server (runs on python:3.12-alpine in <2s)
_LAB_SCRIPT = """import http.server, json, os, socketserver, time, urllib.parse
PORT = int(os.environ.get("LAB_PORT", "8888"))
START = time.time()
INFO = {
    "workload_id": os.environ.get("SARRERA_WORKLOAD_ID", "unknown"),
    "workload_name": os.environ.get("SARRERA_WORKLOAD_NAME", "lab"),
    "project_id": os.environ.get("SARRERA_PROJECT_ID", "default"),
    "gpu_emulated": os.environ.get("SARRERA_GPU_EMULATED", "false") == "true",
    "assigned_gpus": os.environ.get("SARRERA_ASSIGNED_GPUS", ""),
    "gpu_fraction": os.environ.get("SARRERA_GPU_FRACTION", "0"),
    "vram_limit_mb": os.environ.get("SARRERA_VRAM_LIMIT_MB", "0"),
}
HTML = '''<!doctype html><html><head><meta charset="utf-8"><title>Sarrera Lab</title>
<style>body{font-family:system-ui,sans-serif;background:#0f172a;color:#e2e8f0;margin:0;padding:32px}
.card{max-width:860px;margin:0 auto;background:#1e293b;border:1px solid #334155;border-radius:12px;padding:24px}
.badge{display:inline-block;background:#0ea5e9;color:#082f49;font-weight:700;padding:3px 10px;border-radius:999px;font-size:12px}
.emu{background:#f59e0b;color:#451a03}
textarea{width:100%;height:140px;background:#020617;color:#38bdf8;border:1px solid #334155;border-radius:8px;padding:12px;font-family:monospace;font-size:14px;box-sizing:border-box}
button{margin-top:10px;background:#10b981;color:#022c22;border:0;border-radius:8px;padding:10px 18px;font-weight:700;cursor:pointer}
pre{background:#020617;border:1px solid #334155;border-radius:8px;padding:12px;min-height:80px;white-space:pre-wrap;color:#a7f3d0}
.grid{display:grid;grid-template-columns:repeat(3,1fr);gap:10px;margin:16px 0}
.stat{background:#0f172a;border:1px solid #334155;border-radius:8px;padding:10px;font-size:13px}
</style></head><body><div class="card">
<h2>Sarrera Interactive Lab <span class="badge''' + (' emu' if INFO['gpu_emulated'] else '') + '''">''' + ('GPU EMULATED' if INFO['gpu_emulated'] else 'NATIVE GPU/CPU') + '''</span></h2>
<div class="grid">
<div class="stat"><b>Workload</b><br>''' + INFO['workload_name'] + ''' (''' + INFO['workload_id'] + ''')</div>
<div class="stat"><b>Project</b><br>''' + INFO['project_id'] + '''</div>
<div class="stat"><b>GPU / VRAM</b><br>''' + (INFO['assigned_gpus'] or 'CPU-only') + ''' (''' + INFO['gpu_fraction'] + ''' / ''' + INFO['vram_limit_mb'] + ''' MB)</div>
</div>
<label><b>Python Snippet</b></label>
<textarea id="code">import os, platform\nprint("Hello from Sarrera Lab!", platform.machine())\nprint("Assigned GPU:", os.environ.get("SARRERA_ASSIGNED_GPUS"))\nprint("VRAM limit MB:", os.environ.get("SARRERA_VRAM_LIMIT_MB"))\n</textarea>
<button onclick="runCode()">Run Cell</button>
<pre id="out">Ready.</pre>
</div><script>
async function runCode(){
  const r = await fetch('./api/exec', {method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({code: document.getElementById('code').value})});
  const d = await r.json();
  document.getElementById('out').textContent = d.output || d.error || '';
}
</script></body></html>'''
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args): print("[lab]", fmt % args, flush=True)
    def _send(self, code, body, ct="application/json"):
        b = body if isinstance(body, bytes) else body.encode("utf-8")
        self.send_response(code); self.send_header("Content-Type", ct); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if self.path.startswith("/api/info"):
            return self._send(200, json.dumps({**INFO, "uptime_s": round(time.time() - START, 1)}))
        return self._send(200, HTML, "text/html; charset=utf-8")
    def do_POST(self):
        if self.path.startswith("/api/exec"):
            import io, contextlib
            n = int(self.headers.get("Content-Length") or "0")
            code = json.loads(self.rfile.read(n) or b"{}").get("code", "")
            buf = io.StringIO()
            try:
                with contextlib.redirect_stdout(buf): exec(code, {"__name__": "__main__"})
                return self._send(200, json.dumps({"output": buf.getvalue()}))
            except Exception as exc:
                return self._send(200, json.dumps({"error": str(exc), "output": buf.getvalue()}))
        return self._send(404, json.dumps({"error": "not found"}))
print(f"Sarrera Interactive Lab listening on :{PORT} ({INFO})", flush=True)
socketserver.ThreadingTCPServer.allow_reuse_address = True
with socketserver.ThreadingTCPServer(("0.0.0.0", PORT), H) as s:
    s.serve_forever()
"""

# Checkpoint-aware training simulation that handles SIGTERM cleanly for preemption tests
_TRAIN_SCRIPT = """import os, signal, time
stop_flag = False
def _on_term(sig, frame):
    global stop_flag
    print(f"[train] Received signal {sig}; saving checkpoint to /workspace/checkpoint.pt ...", flush=True)
    try:
        os.makedirs("/workspace", exist_ok=True)
        with open("/workspace/checkpoint.txt", "w") as f:
            f.write(f"checkpointed_at={int(time.time())}\\n")
    except Exception as e:
        print(f"[train] checkpoint note: {e}", flush=True)
    stop_flag = True
signal.signal(signal.SIGTERM, _on_term)
steps = int(os.environ.get("TRAIN_STEPS", "60"))
print(f"[train] Starting job={os.environ.get('SARRERA_WORKLOAD_NAME')} gpu={os.environ.get('SARRERA_ASSIGNED_GPUS')} emulated={os.environ.get('SARRERA_GPU_EMULATED')} steps={steps}", flush=True)
for i in range(1, steps + 1):
    if stop_flag:
        print(f"[train] Gracefully preempted at step {i-1}/{steps}", flush=True)
        raise SystemExit(0)
    loss = round(2.5 / (1 + i * 0.15), 4)
    print(f"[train] step {i}/{steps} loss={loss} vram_limit_mb={os.environ.get('SARRERA_VRAM_LIMIT_MB')}", flush=True)
    time.sleep(float(os.environ.get("TRAIN_STEP_SEC", "1.0")))
print("[train] Training completed cleanly.", flush=True)
"""

# Fast emulated OpenAI-compatible inference server (python:3.12-alpine)
_MOCK_INFER_SCRIPT = """import http.server, json, os, socketserver, time
PORT = int(os.environ.get("SERVE_PORT", "8000"))
ALIAS = os.environ.get("MODEL_ALIAS", "sarrera-emulated-llm")
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args): print("[infer]", fmt % args, flush=True)
    def _send(self, code, data):
        b = json.dumps(data).encode("utf-8")
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if self.path.endswith("/models"):
            return self._send(200, {"object": "list", "data": [{"id": ALIAS, "object": "model", "owned_by": "sarrera-workloads"}]})
        return self._send(200, {"status": "ok", "model": ALIAS, "emulated_gpu": os.environ.get("SARRERA_GPU_EMULATED")})
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or "0")
        body = json.loads(self.rfile.read(n) or b"{}")
        msgs = body.get("messages") or []
        last = msgs[-1].get("content", "") if msgs else ""
        reply = f"[{ALIAS} emulated inference] Received: {str(last)[:160]}"
        return self._send(200, {
            "id": f"chatcmpl-sarrera-{int(time.time())}",
            "object": "chat.completion",
            "created": int(time.time()),
            "model": ALIAS,
            "choices": [{"index": 0, "message": {"role": "assistant", "content": reply}, "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 12, "completion_tokens": 18, "total_tokens": 30},
        })
print(f"Sarrera Emulated Inference Server '{ALIAS}' listening on :{PORT}", flush=True)
socketserver.ThreadingTCPServer.allow_reuse_address = True
with socketserver.ThreadingTCPServer(("0.0.0.0", PORT), H) as s:
    s.serve_forever()
"""


def _b64_py_cmd(script: str) -> List[str]:
    encoded = base64.b64encode(script.encode("utf-8")).decode("ascii")
    return ["python3", "-c", f"import base64; exec(base64.b64decode('{encoded}').decode('utf-8'))"]


def _slug(value: str, fallback: str = "item") -> str:
    s = re.sub(r"[^a-zA-Z0-9_-]", "-", str(value or "").strip().lower()).strip("-_")
    return (s or fallback)[:48]


class WorkloadError(RuntimeError):
    def __init__(self, message: str, status: int = 400, payload: Optional[Dict[str, Any]] = None) -> None:
        super().__init__(message)
        self.message = message
        self.status = status
        self.payload = payload or {}


class WorkloadsStore:
    def __init__(self, db_path: str = DEFAULT_DB_PATH) -> None:
        self.db_path = self._resolve_db_path(db_path)
        self._lock = threading.RLock()
        self._init_db()
        self._seed_defaults()

    @staticmethod
    def _resolve_db_path(candidate: str) -> str:
        parent = os.path.dirname(os.path.abspath(candidate))
        try:
            os.makedirs(parent, exist_ok=True)
            if os.access(parent, os.W_OK):
                return candidate
        except OSError:
            pass
        return "/tmp/sarrera_workloads.db"

    def _conn(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.db_path, timeout=15.0, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    def _init_db(self) -> None:
        with self._lock:
            with self._conn() as conn:
                conn.executescript("""
                CREATE TABLE IF NOT EXISTS projects (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    department TEXT NOT NULL DEFAULT 'General',
                    description TEXT NOT NULL DEFAULT '',
                    group_id TEXT NOT NULL DEFAULT 'default',
                    pool_id TEXT NOT NULL DEFAULT 'pool-gpu-premium',
                    deserved_gpus REAL NOT NULL DEFAULT 1.0,
                    limit_gpus REAL NOT NULL DEFAULT 2.0,
                    deserved_vram_gb REAL NOT NULL DEFAULT 24.0,
                    limit_vram_gb REAL NOT NULL DEFAULT 48.0,
                    over_quota_weight REAL NOT NULL DEFAULT 1.0,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS environments (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    description TEXT NOT NULL DEFAULT '',
                    kind TEXT NOT NULL,
                    image TEXT NOT NULL,
                    port INTEGER NOT NULL DEFAULT 0,
                    preserve_base_path INTEGER NOT NULL DEFAULT 0,
                    command_json TEXT NOT NULL DEFAULT '[]',
                    env_json TEXT NOT NULL DEFAULT '{}',
                    is_builtin INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS compute_profiles (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    description TEXT NOT NULL DEFAULT '',
                    pool_id TEXT NOT NULL DEFAULT 'pool-gpu-premium',
                    gpu_fraction REAL NOT NULL DEFAULT 0.0,
                    vram_gb REAL NOT NULL DEFAULT 0.0,
                    cpu_cores REAL NOT NULL DEFAULT 2.0,
                    ram_gb REAL NOT NULL DEFAULT 4.0,
                    sharing_mode TEXT NOT NULL DEFAULT 'cpu_only',
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS data_sources (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    uri TEXT NOT NULL,
                    mount_path TEXT NOT NULL DEFAULT '/data',
                    read_only INTEGER NOT NULL DEFAULT 0,
                    project_id TEXT NOT NULL DEFAULT '',
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS templates (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    description TEXT NOT NULL DEFAULT '',
                    kind TEXT NOT NULL,
                    environment_id TEXT NOT NULL,
                    compute_profile_id TEXT NOT NULL,
                    data_source_ids_json TEXT NOT NULL DEFAULT '[]',
                    default_idle_timeout_min INTEGER NOT NULL DEFAULT 30,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS workers (
                    node_name TEXT PRIMARY KEY,
                    worker_url TEXT NOT NULL,
                    pool_id TEXT NOT NULL DEFAULT 'pool-gpu-premium',
                    role TEXT NOT NULL DEFAULT 'gpu-worker',
                    enabled INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS workloads (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    project_id TEXT NOT NULL,
                    owner TEXT NOT NULL,
                    group_id TEXT NOT NULL DEFAULT 'default',
                    template_id TEXT NOT NULL DEFAULT '',
                    environment_id TEXT NOT NULL,
                    compute_profile_id TEXT NOT NULL,
                    image TEXT NOT NULL,
                    command_json TEXT NOT NULL DEFAULT '[]',
                    env_json TEXT NOT NULL DEFAULT '{}',
                    data_source_ids_json TEXT NOT NULL DEFAULT '[]',
                    pool_id TEXT NOT NULL,
                    gpu_fraction REAL NOT NULL DEFAULT 0.0,
                    vram_gb REAL NOT NULL DEFAULT 0.0,
                    cpu_cores REAL NOT NULL DEFAULT 2.0,
                    ram_gb REAL NOT NULL DEFAULT 4.0,
                    sharing_mode TEXT NOT NULL DEFAULT 'cpu_only',
                    container_port INTEGER NOT NULL DEFAULT 0,
                    preserve_base_path INTEGER NOT NULL DEFAULT 0,
                    volume_name TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT 'QUEUED',
                    status_reason TEXT NOT NULL DEFAULT 'queued_for_scheduler',
                    node_name TEXT NOT NULL DEFAULT '',
                    worker_url TEXT NOT NULL DEFAULT '',
                    worker_host TEXT NOT NULL DEFAULT '',
                    container_id TEXT NOT NULL DEFAULT '',
                    host_port INTEGER NOT NULL DEFAULT 0,
                    assigned_gpus_json TEXT NOT NULL DEFAULT '[]',
                    emulated_gpu INTEGER NOT NULL DEFAULT 0,
                    preemptible INTEGER NOT NULL DEFAULT 0,
                    preemption_count INTEGER NOT NULL DEFAULT 0,
                    idle_timeout_min INTEGER NOT NULL DEFAULT 30,
                    model_alias TEXT NOT NULL DEFAULT '',
                    litellm_model_id TEXT NOT NULL DEFAULT '',
                    exit_code INTEGER,
                    created_at INTEGER NOT NULL,
                    started_at INTEGER,
                    finished_at INTEGER,
                    last_activity_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS workload_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    workload_id TEXT NOT NULL,
                    event_type TEXT NOT NULL,
                    message TEXT NOT NULL,
                    actor TEXT NOT NULL DEFAULT 'system',
                    details_json TEXT NOT NULL DEFAULT '{}',
                    created_at INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_wl_status ON workloads(status);
                CREATE INDEX IF NOT EXISTS idx_wl_project ON workloads(project_id);
                CREATE INDEX IF NOT EXISTS idx_wl_events ON workload_events(workload_id);
                """)

    def _seed_defaults(self) -> None:
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                projects = [
                    ("proj-ai-research", "AI Research", "R&D", "Interactive labs & fine-tuning with guaranteed GPU quota", "default", "pool-gpu-premium", 1.0, 2.0, 24.0, 48.0, 2.0),
                    ("proj-ml-ops", "MLOps & Serving", "Platform", "Production inference endpoints & batch pipelines", "default", "pool-gpu-premium", 1.0, 2.0, 24.0, 48.0, 1.0),
                    ("proj-sandbox", "Sandbox CPU", "Engineering", "Lightweight CPU-only exploration and testing", "default", "pool-cpu", 0.0, 0.0, 0.0, 0.0, 1.0),
                ]
                for p in projects:
                    conn.execute(
                        "INSERT OR IGNORE INTO projects (id,name,department,description,group_id,pool_id,deserved_gpus,limit_gpus,deserved_vram_gb,limit_vram_gb,over_quota_weight,created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                        (*p, now),
                    )

                envs = [
                    (
                        "env-sarrera-lab", "Sarrera Interactive Lab",
                        "Ultra-fast self-contained Python Lab UI with GPU emulation telemetry (<2s boot).",
                        "workspace", "python:3.12-alpine", 8888, 0,
                        json.dumps(_b64_py_cmd(_LAB_SCRIPT)), json.dumps({"LAB_PORT": "8888"}), 1,
                    ),
                    (
                        "env-jupyter-pytorch", "JupyterLab Data Science",
                        "Standard JupyterLab notebook environment (use on nodes with image pull).",
                        "workspace", "quay.io/jupyter/minimal-notebook:latest", 8888, 1,
                        json.dumps(["start-notebook.sh", "--IdentityProvider.token=", "--ServerApp.allow_origin=*"]),
                        json.dumps({"JUPYTER_ENABLE_LAB": "yes"}), 1,
                    ),
                    (
                        "env-vscode-server", "VS Code Web (code-server)",
                        "Browser-based VS Code IDE persisted in your project volume.",
                        "workspace", "codercom/code-server:latest", 8080, 0,
                        json.dumps(["--bind-addr", "0.0.0.0:8080", "--auth", "none", "/workspace"]),
                        json.dumps({}), 1,
                    ),
                    (
                        "env-pytorch-train", "PyTorch Training (Checkpoint-Aware)",
                        "Batch training runtime with SIGTERM checkpoint handler for preemption.",
                        "training", "python:3.12-alpine", 0, 0,
                        json.dumps(_b64_py_cmd(_TRAIN_SCRIPT)), json.dumps({"TRAIN_STEPS": "60", "TRAIN_STEP_SEC": "1.0"}), 1,
                    ),
                    (
                        "env-sarrera-mock-inference", "Fast OpenAI Inference (Emulated)",
                        "Zero-delay OpenAI-compatible inference server to test LiteLLM auto-registration.",
                        "inference", "python:3.12-alpine", 8000, 0,
                        json.dumps(_b64_py_cmd(_MOCK_INFER_SCRIPT)), json.dumps({"SERVE_PORT": "8000"}), 1,
                    ),
                    (
                        "env-vllm-serve", "vLLM OpenAI Server",
                        "Production vLLM serving container for real NVIDIA GPU clusters.",
                        "inference", "vllm/vllm-openai:latest", 8000, 0,
                        json.dumps([]), json.dumps({}), 1,
                    ),
                ]
                for e in envs:
                    conn.execute(
                        "INSERT OR IGNORE INTO environments (id,name,description,kind,image,port,preserve_base_path,command_json,env_json,is_builtin,created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                        (*e, now),
                    )

                profiles = [
                    ("comp-cpu-small", "CPU Small (2 vCPU / 2 GB)", "Lightweight CPU-only profile", "pool-cpu", 0.0, 0.0, 2.0, 2.0, "cpu_only"),
                    ("comp-gpu-quarter", "0.25 GPU · 6 GB VRAM", "Soft fractional MPS slice for notebooks & small models", "pool-gpu-premium", 0.25, 6.0, 2.0, 4.0, "mps_soft_fraction"),
                    ("comp-gpu-half", "0.5 GPU · 12 GB VRAM", "Soft fractional MPS slice for experimentation & inference", "pool-gpu-premium", 0.5, 12.0, 2.0, 6.0, "mps_soft_fraction"),
                    ("comp-gpu-1x", "1.0 GPU · 24 GB VRAM", "Full dedicated GPU for training & large inference", "pool-gpu-premium", 1.0, 24.0, 4.0, 12.0, "exclusive"),
                    ("comp-gpu-2x", "2.0 GPUs · 48 GB VRAM", "Dual GPU allocation on a single worker node", "pool-gpu-premium", 2.0, 48.0, 8.0, 24.0, "exclusive"),
                ]
                for c in profiles:
                    conn.execute(
                        "INSERT OR IGNORE INTO compute_profiles (id,name,description,pool_id,gpu_fraction,vram_gb,cpu_cores,ram_gb,sharing_mode,created_at) VALUES (?,?,?,?,?,?,?,?,?,?)",
                        (*c, now),
                    )

                data_sources = [
                    ("ds-project-home", "Project Persistent Home", "volume", "sarrera_ws_home", "/workspace", 0, ""),
                    ("ds-minio-datasets", "MinIO Enterprise Datasets", "minio", "s3://sarrera-datasets", "/data/datasets", 1, ""),
                ]
                for d in data_sources:
                    conn.execute(
                        "INSERT OR IGNORE INTO data_sources (id,name,kind,uri,mount_path,read_only,project_id,created_at) VALUES (?,?,?,?,?,?,?,?)",
                        (*d, now),
                    )

                templates = [
                    ("tpl-quick-lab", "Quick Python Lab (0.5 GPU)", "1-click browser lab with live emulated GPU telemetry (<2s startup).", "workspace", "env-sarrera-lab", "comp-gpu-half", json.dumps(["ds-project-home"]), 30),
                    ("tpl-jupyter-gpu", "JupyterLab GPU (0.5 GPU)", "Interactive JupyterLab notebook on a fractional GPU slice.", "workspace", "env-jupyter-pytorch", "comp-gpu-half", json.dumps(["ds-project-home", "ds-minio-datasets"]), 30),
                    ("tpl-vscode-gpu", "VS Code Web (0.5 GPU)", "Full browser IDE connected to your persistent project volume.", "workspace", "env-vscode-server", "comp-gpu-half", json.dumps(["ds-project-home"]), 45),
                    ("tpl-train-lora", "Batch Training (1.0 GPU)", "Preemptible checkpoint-aware training job.", "training", "env-pytorch-train", "comp-gpu-1x", json.dumps(["ds-project-home", "ds-minio-datasets"]), 0),
                    ("tpl-inference-fast", "Fast Inference (0.5 GPU, Auto-LiteLLM)", "Instant OpenAI endpoint automatically published to Sarrera Gateway.", "inference", "env-sarrera-mock-inference", "comp-gpu-half", json.dumps([]), 0),
                    ("tpl-inference-vllm", "vLLM Server (1.0 GPU, Auto-LiteLLM)", "Production vLLM OpenAI endpoint for physical GPU nodes.", "inference", "env-vllm-serve", "comp-gpu-1x", json.dumps(["ds-minio-datasets"]), 0),
                ]
                for t in templates:
                    conn.execute(
                        "INSERT OR IGNORE INTO templates (id,name,description,kind,environment_id,compute_profile_id,data_source_ids_json,default_idle_timeout_min,created_at) VALUES (?,?,?,?,?,?,?,?,?)",
                        (*t, now),
                    )

    # ------------------------------------------------------------------
    # Serialization helpers
    # ------------------------------------------------------------------
    @staticmethod
    def _row_to_workload(row: sqlite3.Row) -> Dict[str, Any]:
        d = dict(row)
        d["command"] = json.loads(d.pop("command_json") or "[]")
        d["env"] = json.loads(d.pop("env_json") or "{}")
        d["data_source_ids"] = json.loads(d.pop("data_source_ids_json") or "[]")
        d["assigned_gpus"] = json.loads(d.pop("assigned_gpus_json") or "[]")
        d["preserve_base_path"] = bool(d.get("preserve_base_path"))
        d["emulated_gpu"] = bool(d.get("emulated_gpu"))
        d["preemptible"] = bool(d.get("preemptible"))
        d["access_url"] = f"/ws/{d['id']}/" if d["kind"] == "workspace" else ""
        return d

    @staticmethod
    def _row_to_env(row: sqlite3.Row) -> Dict[str, Any]:
        d = dict(row)
        d["command"] = json.loads(d.pop("command_json") or "[]")
        d["env"] = json.loads(d.pop("env_json") or "{}")
        d["preserve_base_path"] = bool(d.get("preserve_base_path"))
        d["is_builtin"] = bool(d.get("is_builtin"))
        return d

    @staticmethod
    def _row_to_template(row: sqlite3.Row) -> Dict[str, Any]:
        d = dict(row)
        d["data_source_ids"] = json.loads(d.pop("data_source_ids_json") or "[]")
        return d

    # ------------------------------------------------------------------
    # RBAC helper
    # ------------------------------------------------------------------
    def can_access_workload(
        self,
        actor: str,
        role: str,
        groups: List[str],
        workload: Dict[str, Any],
    ) -> bool:
        if str(role or "").lower() == "admin" or "admin" in [g.lower() for g in groups]:
            return True
        if actor and actor.lower() == str(workload.get("owner") or "").lower():
            return True
        wl_group = str(workload.get("group_id") or "").strip().lower()
        if wl_group and wl_group != "default" and wl_group in [g.lower() for g in groups]:
            return True
        proj = self.get_project(str(workload.get("project_id") or ""))
        if proj:
            pg = str(proj.get("group_id") or "").strip().lower()
            if pg and pg != "default" and pg in [g.lower() for g in groups]:
                return True
        return False

    # ------------------------------------------------------------------
    # CRUD: Projects
    # ------------------------------------------------------------------
    def list_projects(self) -> List[Dict[str, Any]]:
        with self._conn() as conn:
            return [dict(r) for r in conn.execute("SELECT * FROM projects ORDER BY id").fetchall()]

    def get_project(self, project_id: str) -> Optional[Dict[str, Any]]:
        with self._conn() as conn:
            r = conn.execute("SELECT * FROM projects WHERE id = ?", (project_id,)).fetchone()
            return dict(r) if r else None

    def upsert_project(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        pid = _slug(payload.get("id") or payload.get("name"), "project")
        name = str(payload.get("name") or pid).strip()
        dept = str(payload.get("department") or "General").strip()
        desc = str(payload.get("description") or "").strip()
        group_id = str(payload.get("group_id") or "default").strip()
        pool_id = str(payload.get("pool_id") or "pool-gpu-premium").strip()
        deserved_gpus = max(0.0, float(payload.get("deserved_gpus", 0.0)))
        limit_gpus = max(deserved_gpus, float(payload.get("limit_gpus", max(deserved_gpus, 1.0))))
        deserved_vram = max(0.0, float(payload.get("deserved_vram_gb", deserved_gpus * 24.0)))
        limit_vram = max(deserved_vram, float(payload.get("limit_vram_gb", limit_gpus * 24.0)))
        weight = max(0.1, float(payload.get("over_quota_weight", 1.0)))
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    """INSERT INTO projects (id,name,department,description,group_id,pool_id,deserved_gpus,limit_gpus,deserved_vram_gb,limit_vram_gb,over_quota_weight,created_at)
                       VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                       ON CONFLICT(id) DO UPDATE SET
                         name=excluded.name, department=excluded.department, description=excluded.description,
                         group_id=excluded.group_id, pool_id=excluded.pool_id,
                         deserved_gpus=excluded.deserved_gpus, limit_gpus=excluded.limit_gpus,
                         deserved_vram_gb=excluded.deserved_vram_gb, limit_vram_gb=excluded.limit_vram_gb,
                         over_quota_weight=excluded.over_quota_weight""",
                    (pid, name, dept, desc, group_id, pool_id, deserved_gpus, limit_gpus, deserved_vram, limit_vram, weight, now),
                )
        return self.get_project(pid) or {}

    def delete_project(self, project_id: str) -> bool:
        with self._lock:
            with self._conn() as conn:
                cur = conn.execute("DELETE FROM projects WHERE id = ?", (project_id,))
                return cur.rowcount > 0

    # ------------------------------------------------------------------
    # CRUD: Environments, Compute Profiles, Data Sources, Templates, Workers
    # ------------------------------------------------------------------
    def list_environments(self) -> List[Dict[str, Any]]:
        with self._conn() as conn:
            return [self._row_to_env(r) for r in conn.execute("SELECT * FROM environments ORDER BY kind, id").fetchall()]

    def get_environment(self, env_id: str) -> Optional[Dict[str, Any]]:
        with self._conn() as conn:
            r = conn.execute("SELECT * FROM environments WHERE id = ?", (env_id,)).fetchone()
            return self._row_to_env(r) if r else None

    def upsert_environment(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        eid = _slug(payload.get("id") or payload.get("name"), "env")
        kind = str(payload.get("kind") or "workspace").lower()
        if kind not in VALID_KINDS:
            raise WorkloadError(f"Invalid kind '{kind}'", status=400)
        image = str(payload.get("image") or "").strip()
        if not image:
            raise WorkloadError("image is required", status=400)
        cmd = payload.get("command") if isinstance(payload.get("command"), list) else []
        env_map = payload.get("env") if isinstance(payload.get("env"), dict) else {}
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    """INSERT INTO environments (id,name,description,kind,image,port,preserve_base_path,command_json,env_json,is_builtin,created_at)
                       VALUES (?,?,?,?,?,?,?,?,?,0,?)
                       ON CONFLICT(id) DO UPDATE SET
                         name=excluded.name, description=excluded.description, kind=excluded.kind,
                         image=excluded.image, port=excluded.port, preserve_base_path=excluded.preserve_base_path,
                         command_json=excluded.command_json, env_json=excluded.env_json""",
                    (
                        eid, str(payload.get("name") or eid).strip(), str(payload.get("description") or "").strip(),
                        kind, image, max(0, int(payload.get("port") or 0)),
                        1 if payload.get("preserve_base_path") else 0,
                        json.dumps(cmd), json.dumps(env_map), now,
                    ),
                )
        return self.get_environment(eid) or {}

    def delete_environment(self, env_id: str) -> bool:
        with self._lock:
            with self._conn() as conn:
                return conn.execute("DELETE FROM environments WHERE id = ?", (env_id,)).rowcount > 0

    def list_compute_profiles(self) -> List[Dict[str, Any]]:
        with self._conn() as conn:
            return [dict(r) for r in conn.execute("SELECT * FROM compute_profiles ORDER BY gpu_fraction, vram_gb").fetchall()]

    def get_compute_profile(self, cid: str) -> Optional[Dict[str, Any]]:
        with self._conn() as conn:
            r = conn.execute("SELECT * FROM compute_profiles WHERE id = ?", (cid,)).fetchone()
            return dict(r) if r else None

    def upsert_compute_profile(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        cid = _slug(payload.get("id") or payload.get("name"), "compute")
        gpu_frac = max(0.0, float(payload.get("gpu_fraction", 0.0)))
        mode = str(payload.get("sharing_mode") or ("cpu_only" if gpu_frac <= 0 else ("mps_soft_fraction" if gpu_frac < 1.0 else "exclusive"))).lower()
        if mode not in VALID_SHARING_MODES:
            mode = "mps_soft_fraction" if 0 < gpu_frac < 1 else ("cpu_only" if gpu_frac == 0 else "exclusive")
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    """INSERT INTO compute_profiles (id,name,description,pool_id,gpu_fraction,vram_gb,cpu_cores,ram_gb,sharing_mode,created_at)
                       VALUES (?,?,?,?,?,?,?,?,?,?)
                       ON CONFLICT(id) DO UPDATE SET
                         name=excluded.name, description=excluded.description, pool_id=excluded.pool_id,
                         gpu_fraction=excluded.gpu_fraction, vram_gb=excluded.vram_gb,
                         cpu_cores=excluded.cpu_cores, ram_gb=excluded.ram_gb, sharing_mode=excluded.sharing_mode""",
                    (
                        cid, str(payload.get("name") or cid).strip(), str(payload.get("description") or "").strip(),
                        str(payload.get("pool_id") or "pool-gpu-premium").strip(),
                        gpu_frac, max(0.0, float(payload.get("vram_gb", 0.0))),
                        max(0.25, float(payload.get("cpu_cores", 2.0))), max(0.5, float(payload.get("ram_gb", 4.0))),
                        mode, now,
                    ),
                )
        return self.get_compute_profile(cid) or {}

    def delete_compute_profile(self, cid: str) -> bool:
        with self._lock:
            with self._conn() as conn:
                return conn.execute("DELETE FROM compute_profiles WHERE id = ?", (cid,)).rowcount > 0

    def list_data_sources(self) -> List[Dict[str, Any]]:
        with self._conn() as conn:
            out = []
            for r in conn.execute("SELECT * FROM data_sources ORDER BY id").fetchall():
                d = dict(r)
                d["read_only"] = bool(d.get("read_only"))
                out.append(d)
            return out

    def upsert_data_source(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        did = _slug(payload.get("id") or payload.get("name"), "ds")
        kind = str(payload.get("kind") or "volume").lower()
        if kind not in ("volume", "minio", "git", "nfs"):
            raise WorkloadError(f"Invalid data source kind '{kind}'", status=400)
        uri = str(payload.get("uri") or "").strip()
        if not uri:
            raise WorkloadError("uri is required", status=400)
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    """INSERT INTO data_sources (id,name,kind,uri,mount_path,read_only,project_id,created_at)
                       VALUES (?,?,?,?,?,?,?,?)
                       ON CONFLICT(id) DO UPDATE SET
                         name=excluded.name, kind=excluded.kind, uri=excluded.uri,
                         mount_path=excluded.mount_path, read_only=excluded.read_only, project_id=excluded.project_id""",
                    (
                        did, str(payload.get("name") or did).strip(), kind, uri,
                        str(payload.get("mount_path") or "/data").strip(),
                        1 if payload.get("read_only") else 0,
                        str(payload.get("project_id") or "").strip(), now,
                    ),
                )
        return next((d for d in self.list_data_sources() if d["id"] == did), {})

    def delete_data_source(self, did: str) -> bool:
        with self._lock:
            with self._conn() as conn:
                return conn.execute("DELETE FROM data_sources WHERE id = ?", (did,)).rowcount > 0

    def list_templates(self) -> List[Dict[str, Any]]:
        with self._conn() as conn:
            return [self._row_to_template(r) for r in conn.execute("SELECT * FROM templates ORDER BY kind, id").fetchall()]

    def get_template(self, tid: str) -> Optional[Dict[str, Any]]:
        with self._conn() as conn:
            r = conn.execute("SELECT * FROM templates WHERE id = ?", (tid,)).fetchone()
            return self._row_to_template(r) if r else None

    def upsert_template(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        tid = _slug(payload.get("id") or payload.get("name"), "tpl")
        kind = str(payload.get("kind") or "workspace").lower()
        if kind not in VALID_KINDS:
            raise WorkloadError(f"Invalid kind '{kind}'", status=400)
        env_id = str(payload.get("environment_id") or "").strip()
        comp_id = str(payload.get("compute_profile_id") or "").strip()
        if not env_id or not comp_id:
            raise WorkloadError("environment_id and compute_profile_id are required", status=400)
        ds_ids = payload.get("data_source_ids") if isinstance(payload.get("data_source_ids"), list) else []
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    """INSERT INTO templates (id,name,description,kind,environment_id,compute_profile_id,data_source_ids_json,default_idle_timeout_min,created_at)
                       VALUES (?,?,?,?,?,?,?,?,?)
                       ON CONFLICT(id) DO UPDATE SET
                         name=excluded.name, description=excluded.description, kind=excluded.kind,
                         environment_id=excluded.environment_id, compute_profile_id=excluded.compute_profile_id,
                         data_source_ids_json=excluded.data_source_ids_json, default_idle_timeout_min=excluded.default_idle_timeout_min""",
                    (
                        tid, str(payload.get("name") or tid).strip(), str(payload.get("description") or "").strip(),
                        kind, env_id, comp_id, json.dumps(ds_ids),
                        max(0, int(payload.get("default_idle_timeout_min", 30))), now,
                    ),
                )
        return self.get_template(tid) or {}

    def delete_template(self, tid: str) -> bool:
        with self._lock:
            with self._conn() as conn:
                return conn.execute("DELETE FROM templates WHERE id = ?", (tid,)).rowcount > 0

    def list_workers(self) -> List[Dict[str, Any]]:
        with self._conn() as conn:
            out = []
            for r in conn.execute("SELECT * FROM workers ORDER BY node_name").fetchall():
                d = dict(r)
                d["enabled"] = bool(d.get("enabled"))
                out.append(d)
            return out

    def upsert_worker(self, node_name: str, worker_url: str, pool_id: str = "pool-gpu-premium", role: str = "gpu-worker", enabled: bool = True) -> Dict[str, Any]:
        nn = _slug(node_name, "worker")
        url = str(worker_url or "").strip().rstrip("/")
        if not url.startswith(("http://", "https://")):
            raise WorkloadError("worker_url must start with http:// or https://", status=400)
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    """INSERT INTO workers (node_name,worker_url,pool_id,role,enabled,created_at)
                       VALUES (?,?,?,?,?,?)
                       ON CONFLICT(node_name) DO UPDATE SET
                         worker_url=excluded.worker_url, pool_id=excluded.pool_id,
                         role=excluded.role, enabled=excluded.enabled""",
                    (nn, url, str(pool_id or "pool-gpu-premium").strip(), str(role or "gpu-worker").strip(), 1 if enabled else 0, now),
                )
        return next((w for w in self.list_workers() if w["node_name"] == nn), {})

    def delete_worker(self, node_name: str) -> bool:
        with self._lock:
            with self._conn() as conn:
                return conn.execute("DELETE FROM workers WHERE node_name = ?", (node_name,)).rowcount > 0

    # ------------------------------------------------------------------
    # Workloads & Events
    # ------------------------------------------------------------------
    def record_event(self, workload_id: str, event_type: str, message: str, actor: str = "system", details: Optional[Dict[str, Any]] = None) -> None:
        now = int(time.time())
        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    "INSERT INTO workload_events (workload_id,event_type,message,actor,details_json,created_at) VALUES (?,?,?,?,?,?)",
                    (workload_id, event_type, message, actor, json.dumps(details or {}), now),
                )

    def list_events(self, workload_id: str, limit: int = 100) -> List[Dict[str, Any]]:
        with self._conn() as conn:
            rows = conn.execute(
                "SELECT * FROM workload_events WHERE workload_id = ? ORDER BY id DESC LIMIT ?",
                (workload_id, max(1, min(500, limit))),
            ).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["details"] = json.loads(d.pop("details_json") or "{}")
                out.append(d)
            return out

    def submit_workload(
        self,
        payload: Dict[str, Any],
        actor: str = "admin",
        group_id: str = "default",
    ) -> Dict[str, Any]:
        template_id = str(payload.get("template_id") or "").strip()
        tpl = self.get_template(template_id) if template_id else None
        if template_id and not tpl:
            raise WorkloadError(f"Template '{template_id}' not found", status=404)

        kind = str(payload.get("kind") or (tpl["kind"] if tpl else "workspace")).strip().lower()
        if kind not in VALID_KINDS:
            raise WorkloadError(f"Invalid kind '{kind}'", status=400)

        project_id = str(payload.get("project_id") or "proj-ai-research").strip()
        project = self.get_project(project_id)
        if not project:
            raise WorkloadError(f"Project '{project_id}' not found", status=404)

        env_id = str(payload.get("environment_id") or (tpl["environment_id"] if tpl else "")).strip()
        env_obj = self.get_environment(env_id) if env_id else None
        image = str(payload.get("image") or (env_obj["image"] if env_obj else "")).strip()
        if not image:
            raise WorkloadError("Either template_id, environment_id, or image is required", status=400)

        comp_id = str(payload.get("compute_profile_id") or (tpl["compute_profile_id"] if tpl else "comp-cpu-small")).strip()
        comp_obj = self.get_compute_profile(comp_id)
        if not comp_obj and "gpu_fraction" not in payload:
            comp_obj = self.get_compute_profile("comp-cpu-small")

        gpu_fraction = float(payload.get("gpu_fraction", comp_obj["gpu_fraction"] if comp_obj else 0.0))
        gpu_fraction = max(0.0, min(8.0, gpu_fraction))
        vram_gb = float(payload.get("vram_gb", comp_obj["vram_gb"] if comp_obj else (gpu_fraction * 24.0)))
        if "gpu_fraction" in payload and "vram_gb" not in payload:
            vram_gb = round(gpu_fraction * 24.0, 2)
        cpu_cores = max(0.25, float(payload.get("cpu_cores", comp_obj["cpu_cores"] if comp_obj else 2.0)))
        ram_gb = max(0.5, float(payload.get("ram_gb", comp_obj["ram_gb"] if comp_obj else 4.0)))
        sharing_mode = str(
            payload.get("sharing_mode")
            or (comp_obj["sharing_mode"] if comp_obj and "gpu_fraction" not in payload else ("cpu_only" if gpu_fraction <= 0 else ("mps_soft_fraction" if gpu_fraction < 1.0 else "exclusive")))
        ).lower()
        pool_id = str(payload.get("pool_id") or (comp_obj["pool_id"] if comp_obj else project["pool_id"])).strip()
        if gpu_fraction <= 0 and not payload.get("pool_id"):
            pool_id = "pool-cpu"

        container_port = int(payload.get("container_port", env_obj["port"] if env_obj else (8000 if kind == "inference" else 0)))
        preserve_base_path = bool(payload.get("preserve_base_path", env_obj["preserve_base_path"] if env_obj else False))

        raw_name = str(payload.get("name") or f"{kind}-{secrets.token_hex(2)}").strip()
        name = _slug(raw_name, kind)
        wid = f"wl-{kind[:2]}-{secrets.token_hex(4)}"

        command = payload.get("command")
        if command is None:
            command = list(env_obj["command"]) if env_obj else []
        elif isinstance(command, str):
            command = ["sh", "-c", command] if command.strip() else []

        env_vars: Dict[str, str] = {}
        if env_obj and isinstance(env_obj.get("env"), dict):
            env_vars.update({str(k): str(v) for k, v in env_obj["env"].items()})
        if isinstance(payload.get("env"), dict):
            env_vars.update({str(k): str(v) for k, v in payload["env"].items()})

        ds_ids = payload.get("data_source_ids")
        if ds_ids is None:
            ds_ids = list(tpl["data_source_ids"]) if tpl else []

        git_repo = str(payload.get("git_repo") or "").strip()
        if git_repo:
            env_vars["SARRERA_GIT_REPO"] = git_repo

        model_alias = str(payload.get("model_alias") or "").strip()
        if kind == "inference" and not model_alias:
            model_alias = f"wl-{name}"
        if model_alias:
            env_vars["MODEL_ALIAS"] = model_alias

        default_idle = int(tpl["default_idle_timeout_min"]) if tpl else (30 if kind == "workspace" else 0)
        idle_timeout_min = max(0, int(payload.get("idle_timeout_min", default_idle))) if kind == "workspace" else 0
        preemptible = bool(payload.get("preemptible", kind == "training"))
        volume_name = f"sarrera_ws_{_slug(project_id)}_{wid}" if kind in ("workspace", "training") else ""
        now = int(time.time())

        with self._lock:
            with self._conn() as conn:
                conn.execute(
                    """INSERT INTO workloads (
                        id,name,kind,project_id,owner,group_id,template_id,environment_id,compute_profile_id,
                        image,command_json,env_json,data_source_ids_json,pool_id,gpu_fraction,vram_gb,
                        cpu_cores,ram_gb,sharing_mode,container_port,preserve_base_path,volume_name,
                        status,status_reason,preemptible,idle_timeout_min,model_alias,created_at,last_activity_at
                    ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                    (
                        wid, name, kind, project_id, actor, group_id or project.get("group_id") or "default",
                        template_id, env_id, comp_id, image, json.dumps(command), json.dumps(env_vars),
                        json.dumps(ds_ids), pool_id, gpu_fraction, vram_gb, cpu_cores, ram_gb, sharing_mode,
                        container_port, 1 if preserve_base_path else 0, volume_name,
                        "QUEUED", "queued_for_scheduler", 1 if preemptible else 0, idle_timeout_min,
                        model_alias, now, now,
                    ),
                )
        self.record_event(wid, "SUBMITTED", f"Workload '{name}' ({kind}) queued in project {project_id}", actor=actor, details={"gpu_fraction": gpu_fraction, "vram_gb": vram_gb, "pool_id": pool_id})
        return self.get_workload(wid) or {}

    def get_workload(self, workload_id: str) -> Optional[Dict[str, Any]]:
        with self._conn() as conn:
            r = conn.execute("SELECT * FROM workloads WHERE id = ?", (workload_id,)).fetchone()
            return self._row_to_workload(r) if r else None

    def list_workloads(
        self,
        kind: Optional[str] = None,
        project_id: Optional[str] = None,
        status: Optional[str] = None,
    ) -> List[Dict[str, Any]]:
        clauses: List[str] = []
        params: List[Any] = []
        if kind:
            clauses.append("kind = ?")
            params.append(kind.lower())
        if project_id:
            clauses.append("project_id = ?")
            params.append(project_id)
        if status:
            clauses.append("status = ?")
            params.append(status.upper())
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        with self._conn() as conn:
            rows = conn.execute(f"SELECT * FROM workloads {where} ORDER BY created_at DESC", params).fetchall()
            return [self._row_to_workload(r) for r in rows]

    def update_workload(self, workload_id: str, fields: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        if not fields:
            return self.get_workload(workload_id)
        cols: List[str] = []
        vals: List[Any] = []
        for k, v in fields.items():
            if k == "assigned_gpus":
                cols.append("assigned_gpus_json = ?")
                vals.append(json.dumps(v))
            elif k in ("emulated_gpu", "preemptible", "preserve_base_path"):
                cols.append(f"{k} = ?")
                vals.append(1 if v else 0)
            else:
                cols.append(f"{k} = ?")
                vals.append(v)
        vals.append(workload_id)
        with self._lock:
            with self._conn() as conn:
                conn.execute(f"UPDATE workloads SET {', '.join(cols)} WHERE id = ?", vals)
        return self.get_workload(workload_id)

    def touch_activity(self, workload_id: str) -> None:
        with self._lock:
            with self._conn() as conn:
                conn.execute("UPDATE workloads SET last_activity_at = ? WHERE id = ?", (int(time.time()), workload_id))

    def delete_workload_row(self, workload_id: str) -> bool:
        with self._lock:
            with self._conn() as conn:
                conn.execute("DELETE FROM workload_events WHERE workload_id = ?", (workload_id,))
                return conn.execute("DELETE FROM workloads WHERE id = ?", (workload_id,)).rowcount > 0
