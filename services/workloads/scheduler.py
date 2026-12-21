"""Zero-K8s Fair-Share Scheduler, Preemption Engine & LiteLLM Inference Bridge.

Implements Run:ai-style scheduling semantics on top of Docker `worker-agent` nodes:
- Polls live GPU telemetry (real `nvidia-smi` or `EMULATED_GPUS`).
- Reconciles `RUNNING` containers (detects completed/failed training jobs).
- Auto-pauses idle `workspace` workloads (frees GPU, keeps persistent volume).
- Schedules `QUEUED` workloads with:
    1. Starved project priority (`allocated < deserved`)
    2. Workload type priority (`workspace` > `inference` > `training`)
    3. Over-quota weighted fair-share (`allocated / over_quota_weight`)
    4. FIFO `created_at`
- Supports `cpu_only`, `exclusive`, `mps_soft_fraction` (fractional VRAM bin-packing),
  and `mig` allocation modes.
- Preempts borrowing `training` jobs (`SIGTERM` checkpoint grace) when a starved
  project needs its guaranteed quota.
- Bridges `inference` workloads to LiteLLM (`/model/new` & `/model/delete`).
"""

from __future__ import annotations

import json
import logging
import os
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

from workloads_engine import WorkloadError, WorkloadsStore

logger = logging.getLogger("sarrera.workloads.scheduler")

_KIND_PRIORITY = {"workspace": 0, "inference": 1, "training": 2}


def parse_worker_nodes_env(raw: str) -> List[Dict[str, str]]:
    """Parse `name=http://ip:8006|pool-gpu-premium,name2=http://ip2:8006|pool-cpu`."""
    out: List[Dict[str, str]] = []
    for entry in str(raw or "").split(","):
        tok = entry.strip()
        if not tok or "=" not in tok:
            continue
        name, rest = tok.split("=", 1)
        pool = "pool-gpu-premium"
        if "|" in rest:
            url, pool = rest.split("|", 1)
        else:
            url = rest
        url = url.strip().rstrip("/")
        if name.strip() and url.startswith(("http://", "https://")):
            out.append({
                "node_name": name.strip(),
                "worker_url": url,
                "pool_id": pool.strip() or "pool-gpu-premium",
                "role": "gpu-worker" if "gpu" in pool.lower() else "cpu-worker",
            })
    return out


class WorkloadsScheduler:
    def __init__(
        self,
        store: WorkloadsStore,
        worker_token: Optional[str] = None,
        litellm_host: Optional[str] = None,
        litellm_master_key: Optional[str] = None,
        discovery_host: Optional[str] = None,
        auth_host: Optional[str] = None,
        poll_interval_sec: int = 5,
    ) -> None:
        self.store = store
        self.worker_token = (worker_token if worker_token is not None else os.environ.get("WORKER_AGENT_TOKEN", "")).strip()
        self.litellm_host = (litellm_host if litellm_host is not None else os.environ.get("LITELLM_HOST", "http://litellm:4000")).rstrip("/")
        self.litellm_master_key = (litellm_master_key if litellm_master_key is not None else os.environ.get("LITELLM_MASTER_KEY", "")).strip()
        self.discovery_host = (discovery_host if discovery_host is not None else os.environ.get("DISCOVERY_HOST", "http://discovery:8001")).rstrip("/")
        self.auth_host = (auth_host if auth_host is not None else os.environ.get("AUTH_HOST", "http://auth:8002")).rstrip("/")
        self.poll_interval_sec = max(1, int(poll_interval_sec))
        self._tick_lock = threading.Lock()
        self._telemetry_cache: Dict[str, Dict[str, Any]] = {}
        self._stop_event = threading.Event()
        self._seed_workers_from_env()

    def _seed_workers_from_env(self) -> None:
        for w in parse_worker_nodes_env(os.environ.get("WORKER_NODES", "")):
            self.store.upsert_worker(w["node_name"], w["worker_url"], w["pool_id"], w["role"])

    # ------------------------------------------------------------------
    # HTTP helpers
    # ------------------------------------------------------------------
    def _worker_request(self, worker_url: str, method: str, path: str, body: Optional[Dict[str, Any]] = None, timeout: float = 15.0) -> Any:
        url = f"{worker_url.rstrip('/')}{path}"
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        if self.worker_token:
            headers["Authorization"] = f"Bearer {self.worker_token}"
        req = urllib.request.Request(url, data=data, method=method.upper(), headers=headers)
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8") or "{}"
            return json.loads(raw)

    def _litellm_request(self, path: str, body: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        if not self.litellm_host or not self.litellm_master_key:
            return None
        url = f"{self.litellm_host}{path}"
        req = urllib.request.Request(
            url,
            data=json.dumps(body).encode("utf-8"),
            method="POST",
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {self.litellm_master_key}",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=6.0) as resp:
                return json.loads(resp.read().decode("utf-8") or "{}")
        except Exception as exc:
            logger.warning("LiteLLM bridge call %s failed: %s", path, exc)
            return None

    def emit_siem_event(self, event_type: str, actor: str, details: Dict[str, Any]) -> None:
        if not self.auth_host:
            return
        try:
            headers = {"Content-Type": "application/json"}
            if self.litellm_master_key:
                headers["Authorization"] = f"Bearer {self.litellm_master_key}"
            req = urllib.request.Request(
                f"{self.auth_host}/auth/security/audit/internal",
                data=json.dumps({
                    "event_type": event_type,
                    "actor": actor,
                    "severity": "INFO",
                    "details": details,
                }).encode("utf-8"),
                method="POST",
                headers=headers,
            )
            urllib.request.urlopen(req, timeout=2.0).close()
        except Exception:
            pass

    def _fetch_ollama_vram_by_host(self) -> Dict[str, float]:
        """Return currently loaded Ollama VRAM (GB) keyed by host IP/name to prevent oversubscription."""
        if not self.discovery_host:
            return {}
        try:
            with urllib.request.urlopen(f"{self.discovery_host}/hosts", timeout=2.5) as resp:
                data = json.loads(resp.read().decode("utf-8") or "{}")
            out: Dict[str, float] = {}
            for h in data.get("hosts") or []:
                hip = str(h.get("host") or "").strip()
                used_bytes = 0
                for rm in h.get("running_models") or []:
                    if isinstance(rm, dict):
                        used_bytes += int(rm.get("size_vram") or 0)
                if hip and used_bytes > 0:
                    out[hip] = round(used_bytes / float(1024 ** 3), 2)
            return out
        except Exception:
            return {}

    # ------------------------------------------------------------------
    # Worker telemetry polling
    # ------------------------------------------------------------------
    def poll_workers(self) -> List[Dict[str, Any]]:
        workers = [w for w in self.store.list_workers() if w.get("enabled")]
        results: List[Dict[str, Any]] = []
        ollama_vram = self._fetch_ollama_vram_by_host()
        for w in workers:
            nn = w["node_name"]
            url = w["worker_url"]
            parsed = urllib.parse.urlparse(url)
            host_ip = parsed.hostname or nn
            try:
                tel = self._worker_request(url, "GET", "/telemetry", timeout=4.0)
                tel["worker_url"] = url
                tel["pool_id"] = w["pool_id"]
                tel["node_name"] = nn
                tel["host_ip"] = host_ip
                tel["reachable"] = True
                tel["ollama_loaded_vram_gb"] = ollama_vram.get(host_ip, 0.0)
                tel["polled_at"] = int(time.time())
            except Exception as exc:
                tel = {
                    "node_name": nn,
                    "worker_url": url,
                    "pool_id": w["pool_id"],
                    "host_ip": host_ip,
                    "reachable": False,
                    "error": str(exc),
                    "emulated_gpu_mode": False,
                    "gpu_count": 0,
                    "gpus": [],
                    "ollama_loaded_vram_gb": 0.0,
                    "polled_at": int(time.time()),
                }
            self._telemetry_cache[nn] = tel
            results.append(tel)
        return results

    def get_cached_telemetry(self, refresh: bool = False) -> List[Dict[str, Any]]:
        if refresh or not self._telemetry_cache:
            return self.poll_workers()
        return list(self._telemetry_cache.values())

    # ------------------------------------------------------------------
    # GPU placement matching
    # ------------------------------------------------------------------
    @staticmethod
    def _find_gpus_on_node(
        node_tel: Dict[str, Any],
        running_on_node: List[Dict[str, Any]],
        gpu_fraction: float,
        vram_gb: float,
        sharing_mode: str,
    ) -> Optional[List[str]]:
        """Check whether a workload fits on `node_tel` considering active DB workloads."""
        if not node_tel.get("reachable"):
            return None
        if gpu_fraction <= 0.0:
            return []

        gpus = node_tel.get("gpus") or []
        if not gpus:
            return None

        # Compute per-GPU used fraction & VRAM from DB RUNNING workloads (authoritative inside tick)
        used_frac: Dict[str, float] = {str(g["id"]): 0.0 for g in gpus}
        used_vram: Dict[str, float] = {str(g["id"]): 0.0 for g in gpus}
        exclusive_busy: set[str] = set()
        for rw in running_on_node:
            assigned = rw.get("assigned_gpus") or []
            if not assigned:
                continue
            per_f = float(rw.get("gpu_fraction") or 0.0) / float(len(assigned))
            per_v = float(rw.get("vram_gb") or 0.0) / float(len(assigned))
            for gid in assigned:
                used_frac[gid] = used_frac.get(gid, 0.0) + per_f
                used_vram[gid] = used_vram.get(gid, 0.0) + per_v
                if rw.get("sharing_mode") == "exclusive" or float(rw.get("gpu_fraction") or 0.0) >= 1.0:
                    exclusive_busy.add(gid)

        # Deduct Ollama loaded VRAM on physical GPU 0 if non-emulated
        ollama_gb = float(node_tel.get("ollama_loaded_vram_gb") or 0.0)
        if ollama_gb > 0 and gpus and not gpus[0].get("emulated"):
            g0 = str(gpus[0]["id"])
            used_vram[g0] = used_vram.get(g0, 0.0) + ollama_gb

        # Multi-GPU request (integer >= 1.0)
        if gpu_fraction >= 1.0:
            needed = int(round(gpu_fraction))
            per_gpu_vram = vram_gb / float(max(1, needed))
            free_ids: List[str] = []
            for g in gpus:
                gid = str(g["id"])
                total_gb = float(g.get("vram_total_mb") or 0) / 1024.0
                if gid in exclusive_busy:
                    continue
                if used_frac.get(gid, 0.0) > 0.001:
                    continue
                if total_gb > 0 and (total_gb - used_vram.get(gid, 0.0)) < (per_gpu_vram - 0.1):
                    continue
                free_ids.append(gid)
                if len(free_ids) == needed:
                    return free_ids
            return None

        # Fractional GPU request (< 1.0)
        candidates: List[Tuple[float, str]] = []
        for g in gpus:
            gid = str(g["id"])
            if gid in exclusive_busy:
                continue
            g_mode = str(g.get("sharing_mode") or "mps_soft_fraction")
            if g_mode == "exclusive" and used_frac.get(gid, 0.0) > 0.001:
                continue
            total_gb = float(g.get("vram_total_mb") or 0) / 1024.0
            rem_frac = 1.0 - used_frac.get(gid, 0.0)
            rem_vram = total_gb - used_vram.get(gid, 0.0)
            if rem_frac + 1e-4 >= gpu_fraction and (total_gb <= 0 or rem_vram + 0.1 >= vram_gb):
                # Best-fit packing: prefer most-filled compatible GPU to leave whole GPUs free
                candidates.append((rem_frac, gid))
        if not candidates:
            return None
        candidates.sort(key=lambda pair: pair[0])
        return [candidates[0][1]]

    # ------------------------------------------------------------------
    # Project allocation accounting (for Fair-Share & Preemption)
    # ------------------------------------------------------------------
    def compute_project_allocations(self) -> Dict[str, Dict[str, Any]]:
        projects = self.store.list_projects()
        running = self.store.list_workloads(status="RUNNING")
        queued = self.store.list_workloads(status="QUEUED")

        alloc_gpus: Dict[str, float] = {}
        alloc_vram: Dict[str, float] = {}
        running_cnt: Dict[str, int] = {}
        queued_cnt: Dict[str, int] = {}

        for w in running:
            pid = w["project_id"]
            alloc_gpus[pid] = alloc_gpus.get(pid, 0.0) + float(w.get("gpu_fraction") or 0.0)
            alloc_vram[pid] = alloc_vram.get(pid, 0.0) + float(w.get("vram_gb") or 0.0)
            running_cnt[pid] = running_cnt.get(pid, 0) + 1
        for w in queued:
            pid = w["project_id"]
            queued_cnt[pid] = queued_cnt.get(pid, 0) + 1

        out: Dict[str, Dict[str, Any]] = {}
        for p in projects:
            pid = p["id"]
            ag = round(alloc_gpus.get(pid, 0.0), 3)
            dg = float(p.get("deserved_gpus") or 0.0)
            lg = float(p.get("limit_gpus") or 0.0)
            qc = queued_cnt.get(pid, 0)
            if qc > 0 and ag < dg:
                state = "STARVED"
            elif ag > dg + 1e-4:
                state = "BORROWING"
            elif ag > 0:
                state = "BALANCED"
            else:
                state = "IDLE"
            out[pid] = {
                **p,
                "allocated_gpus": ag,
                "allocated_vram_gb": round(alloc_vram.get(pid, 0.0), 2),
                "running_workloads": running_cnt.get(pid, 0),
                "queued_workloads": qc,
                "status": state,
            }
        return out

    # ------------------------------------------------------------------
    # Lifecycle execution helpers
    # ------------------------------------------------------------------
    def _launch_on_node(self, wl: Dict[str, Any], node_tel: Dict[str, Any], gpu_ids: List[str]) -> bool:
        wid = wl["id"]
        worker_url = node_tel["worker_url"]
        env_map = dict(wl.get("env") or {})
        cmd = list(wl.get("command") or [])
        if wl.get("preserve_base_path") and wl["kind"] == "workspace":
            # Inject Jupyter base_url flag pointing at /ws/<id>/
            cmd.append(f"--ServerApp.base_url=/ws/{wid}")

        launch_body = {
            "workload_id": wid,
            "name": wl["name"],
            "kind": wl["kind"],
            "project_id": wl["project_id"],
            "owner": wl["owner"],
            "image": wl["image"],
            "command": cmd,
            "env": env_map,
            "cpu_cores": wl["cpu_cores"],
            "ram_gb": wl["ram_gb"],
            "gpu_ids": gpu_ids,
            "gpu_fraction": wl["gpu_fraction"],
            "vram_gb": wl["vram_gb"],
            "container_port": wl["container_port"],
            "volume_name": wl["volume_name"],
            "mount_path": "/workspace",
        }
        try:
            self.store.update_workload(wid, {"status": "STARTING", "status_reason": f"launching_on_{node_tel['node_name']}"})
            res = self._worker_request(worker_url, "POST", "/containers/launch", body=launch_body, timeout=180.0)
            host_port = int(res.get("host_port") or 0)
            emulated = bool(res.get("emulated_gpu_mode", False))
            now = int(time.time())
            host_ip = node_tel.get("host_ip") or urllib.parse.urlparse(worker_url).hostname or ""

            litellm_id = ""
            if wl["kind"] == "inference" and wl.get("model_alias") and host_port > 0:
                reg = self._litellm_request("/model/new", {
                    "model_name": wl["model_alias"],
                    "litellm_params": {
                        "model": f"openai/{wl['model_alias']}",
                        "api_base": f"http://{host_ip}:{host_port}/v1",
                        "api_key": "sarrera-local",
                    },
                    "model_info": {
                        "description": f"Sarrera Inference Workload {wid} ({wl['project_id']})",
                        "sarrera_workload_id": wid,
                    },
                })
                if isinstance(reg, dict):
                    litellm_id = str((reg.get("model_info") or {}).get("id") or reg.get("id") or wl["model_alias"])
                    self.store.record_event(wid, "LITELLM_REGISTERED", f"Published model '{wl['model_alias']}' to LiteLLM Gateway", details={"api_base": f"http://{host_ip}:{host_port}/v1"})

            self.store.update_workload(wid, {
                "status": "RUNNING",
                "status_reason": "running_emulated_gpu" if emulated and gpu_ids else "running",
                "node_name": node_tel["node_name"],
                "worker_url": worker_url,
                "worker_host": host_ip,
                "container_id": str(res.get("container_id") or ""),
                "host_port": host_port,
                "assigned_gpus": gpu_ids,
                "emulated_gpu": emulated and bool(gpu_ids),
                "litellm_model_id": litellm_id,
                "started_at": now,
                "last_activity_at": now,
                "finished_at": None,
                "exit_code": None,
            })
            self.store.record_event(
                wid, "STARTED",
                f"Started on {node_tel['node_name']} (GPUs={gpu_ids or ['cpu']}, emulated={emulated}, port={host_port})",
                details={"node_name": node_tel["node_name"], "gpus": gpu_ids, "host_port": host_port, "emulated": emulated},
            )
            self.emit_siem_event("WORKLOAD_STARTED", wl["owner"], {"workload_id": wid, "node": node_tel["node_name"], "gpus": gpu_ids})
            return True
        except Exception as exc:
            logger.warning("Failed launching workload %s on %s: %s", wid, node_tel["node_name"], exc)
            self.store.update_workload(wid, {"status": "FAILED", "status_reason": f"launch_error: {str(exc)[:180]}", "finished_at": int(time.time())})
            self.store.record_event(wid, "LAUNCH_FAILED", str(exc)[:300])
            return False

    def _deregister_litellm(self, wl: Dict[str, Any]) -> None:
        lid = str(wl.get("litellm_model_id") or "").strip()
        if not lid:
            return
        self._litellm_request("/model/delete", {"id": lid})
        self.store.record_event(wl["id"], "LITELLM_REMOVED", f"Removed model '{wl.get('model_alias')}' from LiteLLM Gateway")

    def pause_workload(self, workload_id: str, actor: str = "admin", reason: str = "paused_by_user") -> Dict[str, Any]:
        wl = self.store.get_workload(workload_id)
        if not wl:
            raise WorkloadError("Workload not found", status=404)
        if wl["status"] not in ("RUNNING", "STARTING", "QUEUED"):
            return wl
        if wl.get("container_id") and wl.get("worker_url"):
            try:
                self._worker_request(wl["worker_url"], "POST", f"/containers/{wl['container_id']}/stop", body={"timeout_sec": 10, "remove": False})
            except Exception as exc:
                logger.warning("Error stopping container for pause %s: %s", workload_id, exc)
        self._deregister_litellm(wl)
        updated = self.store.update_workload(workload_id, {
            "status": "PAUSED",
            "status_reason": reason,
            "assigned_gpus": [],
            "host_port": 0,
            "litellm_model_id": "",
        })
        self.store.record_event(workload_id, "PAUSED", f"Paused ({reason}); persistent volume kept, GPU released", actor=actor)
        self.emit_siem_event("WORKLOAD_PAUSED", actor, {"workload_id": workload_id, "reason": reason})
        return updated or wl

    def resume_workload(self, workload_id: str, actor: str = "admin") -> Dict[str, Any]:
        wl = self.store.get_workload(workload_id)
        if not wl:
            raise WorkloadError("Workload not found", status=404)
        if wl["status"] not in ("PAUSED", "STOPPED", "PREEMPTED", "FAILED", "SUCCEEDED"):
            return wl
        updated = self.store.update_workload(workload_id, {
            "status": "QUEUED",
            "status_reason": "requeued_by_resume",
            "last_activity_at": int(time.time()),
            "finished_at": None,
        })
        self.store.record_event(workload_id, "RESUMED", "Re-queued for scheduler placement", actor=actor)
        return updated or wl

    def stop_workload(self, workload_id: str, actor: str = "admin", reason: str = "stopped_by_user") -> Dict[str, Any]:
        wl = self.store.get_workload(workload_id)
        if not wl:
            raise WorkloadError("Workload not found", status=404)
        if wl.get("container_id") and wl.get("worker_url"):
            try:
                self._worker_request(wl["worker_url"], "POST", f"/containers/{wl['container_id']}/stop", body={"timeout_sec": 15, "remove": False})
            except Exception as exc:
                logger.warning("Error stopping workload %s: %s", workload_id, exc)
        self._deregister_litellm(wl)
        updated = self.store.update_workload(workload_id, {
            "status": "STOPPED",
            "status_reason": reason,
            "assigned_gpus": [],
            "host_port": 0,
            "litellm_model_id": "",
            "finished_at": int(time.time()),
        })
        self.store.record_event(workload_id, "STOPPED", f"Stopped ({reason})", actor=actor)
        self.emit_siem_event("WORKLOAD_STOPPED", actor, {"workload_id": workload_id, "reason": reason})
        return updated or wl

    def delete_workload(self, workload_id: str, actor: str = "admin", remove_volume: bool = True) -> bool:
        wl = self.store.get_workload(workload_id)
        if not wl:
            return False
        if wl.get("container_id") and wl.get("worker_url"):
            try:
                self._worker_request(
                    wl["worker_url"],
                    "POST",
                    f"/containers/{wl['container_id']}/remove",
                    body={"force": True, "remove_volume": remove_volume, "volume_name": wl.get("volume_name") or ""},
                )
            except Exception as exc:
                logger.warning("Error removing container %s: %s", workload_id, exc)
        self._deregister_litellm(wl)
        self.emit_siem_event("WORKLOAD_DELETED", actor, {"workload_id": workload_id, "name": wl["name"]})
        return self.store.delete_workload_row(workload_id)

    def get_workload_logs(self, workload_id: str, tail: int = 200) -> str:
        wl = self.store.get_workload(workload_id)
        if not wl:
            raise WorkloadError("Workload not found", status=404)
        if not wl.get("container_id") or not wl.get("worker_url"):
            return ""
        res = self._worker_request(wl["worker_url"], "GET", f"/containers/{wl['container_id']}/logs?tail={tail}", timeout=10.0)
        return str(res.get("logs") or "")

    # ------------------------------------------------------------------
    # Reconciliation Tick
    # ------------------------------------------------------------------
    def tick(self) -> Dict[str, Any]:
        if not self._tick_lock.acquire(blocking=False):
            return {"skipped": True, "reason": "tick_in_progress"}
        try:
            now = int(time.time())
            tels = self.poll_workers()
            tel_by_node = {t["node_name"]: t for t in tels}
            actions: List[str] = []

            # 1. Reconcile RUNNING containers & enforce idle auto-pause
            for wl in self.store.list_workloads(status="RUNNING"):
                wid = wl["id"]
                if wl.get("container_id") and wl.get("worker_url"):
                    try:
                        info = self._worker_request(wl["worker_url"], "GET", f"/containers/{wl['container_id']}/inspect", timeout=4.0)
                        if not info.get("running"):
                            ec = int(info.get("exit_code") or 0)
                            new_status = "SUCCEEDED" if ec == 0 else "FAILED"
                            self._deregister_litellm(wl)
                            self.store.update_workload(wid, {
                                "status": new_status,
                                "status_reason": f"exited_code_{ec}",
                                "exit_code": ec,
                                "assigned_gpus": [],
                                "host_port": 0,
                                "litellm_model_id": "",
                                "finished_at": now,
                            })
                            self.store.record_event(wid, new_status, f"Container exited with code {ec}")
                            actions.append(f"reconciled:{wid}->{new_status}")
                            continue
                    except urllib.error.HTTPError as exc:
                        if exc.code == 404:
                            self.store.update_workload(wid, {
                                "status": "FAILED", "status_reason": "container_missing_on_worker",
                                "assigned_gpus": [], "host_port": 0, "finished_at": now,
                            })
                            actions.append(f"missing:{wid}")
                            continue
                    except Exception:
                        pass

                idle_min = int(wl.get("idle_timeout_min") or 0)
                if wl["kind"] == "workspace" and idle_min > 0:
                    idle_sec = now - int(wl.get("last_activity_at") or wl.get("started_at") or now)
                    if idle_sec >= idle_min * 60:
                        self.pause_workload(wid, actor="scheduler", reason=f"idle_auto_pause_{idle_min}m")
                        actions.append(f"auto_paused:{wid}")

            # 2. Fair-share placement of QUEUED workloads
            proj_alloc = self.compute_project_allocations()
            queued = self.store.list_workloads(status="QUEUED")

            def _sort_key(w: Dict[str, Any]) -> Tuple[int, int, float, int]:
                pa = proj_alloc.get(w["project_id"]) or {}
                deserved = float(pa.get("deserved_gpus") or 0.0)
                allocated = float(pa.get("allocated_gpus") or 0.0)
                weight = max(0.1, float(pa.get("over_quota_weight") or 1.0))
                is_starved = 0 if (allocated < deserved and float(w.get("gpu_fraction") or 0.0) > 0) else 1
                type_prio = _KIND_PRIORITY.get(w["kind"], 2)
                fair_ratio = allocated / weight
                return (is_starved, type_prio, fair_ratio, int(w.get("created_at") or 0))

            queued.sort(key=_sort_key)

            for wl in queued:
                wid = wl["id"]
                pid = wl["project_id"]
                pa = proj_alloc.get(pid) or {}
                req_gpu = float(wl.get("gpu_fraction") or 0.0)
                req_vram = float(wl.get("vram_gb") or 0.0)
                limit_gpus = float(pa.get("limit_gpus") or 0.0)
                deserved_gpus = float(pa.get("deserved_gpus") or 0.0)
                cur_alloc = float(pa.get("allocated_gpus") or 0.0)

                # Enforce hard project GPU limit
                if req_gpu > 0 and limit_gpus > 0 and (cur_alloc + req_gpu) > (limit_gpus + 1e-4):
                    self.store.update_workload(wid, {"status_reason": f"waiting_project_limit ({cur_alloc:.2f}/{limit_gpus:.2f} GPUs)"})
                    continue

                pool_id = wl.get("pool_id") or pa.get("pool_id") or "pool-gpu-premium"
                pool_nodes = [t for t in tels if t.get("reachable") and (t.get("pool_id") == pool_id or (req_gpu <= 0))]
                if not pool_nodes:
                    # Fallback to any reachable worker if pool has no exact match for CPU jobs
                    if req_gpu <= 0:
                        pool_nodes = [t for t in tels if t.get("reachable")]
                if not pool_nodes:
                    self.store.update_workload(wid, {"status_reason": f"no_reachable_worker_in_{pool_id}"})
                    continue

                running_all = self.store.list_workloads(status="RUNNING")
                placed = False
                for node_tel in pool_nodes:
                    on_node = [rw for rw in running_all if rw.get("node_name") == node_tel["node_name"]]
                    gpu_ids = self._find_gpus_on_node(node_tel, on_node, req_gpu, req_vram, wl["sharing_mode"])
                    if gpu_ids is not None:
                        if self._launch_on_node(wl, node_tel, gpu_ids):
                            pa["allocated_gpus"] = cur_alloc + req_gpu
                            proj_alloc[pid] = pa
                            actions.append(f"launched:{wid}@{node_tel['node_name']}")
                            placed = True
                        break

                if placed:
                    continue

                # 3. Preemption if project is STARVED within its deserved quota
                is_starved_req = req_gpu > 0 and (cur_alloc + req_gpu) <= (deserved_gpus + 1e-4)
                if is_starved_req:
                    victim = self._find_preemption_victim(pool_nodes, running_all, proj_alloc, req_gpu, req_vram, wl["sharing_mode"], exclude_project=pid)
                    if victim:
                        vid = victim["id"]
                        v_node = tel_by_node.get(victim["node_name"])
                        self._preempt_workload(victim, reason=f"preempted_for_starved_project_{pid}")
                        actions.append(f"preempted:{vid}->for:{wid}")
                        if v_node:
                            remaining = [rw for rw in self.store.list_workloads(status="RUNNING") if rw.get("node_name") == v_node["node_name"]]
                            gpu_ids = self._find_gpus_on_node(v_node, remaining, req_gpu, req_vram, wl["sharing_mode"])
                            if gpu_ids is not None and self._launch_on_node(wl, v_node, gpu_ids):
                                pa["allocated_gpus"] = cur_alloc + req_gpu
                                proj_alloc[pid] = pa
                                actions.append(f"launched_after_preempt:{wid}@{v_node['node_name']}")
                                continue
                self.store.update_workload(wid, {"status_reason": f"waiting_for_gpu_capacity ({req_gpu:.2f} GPU / {req_vram:.1f} GB)"})

            return {
                "timestamp": now,
                "workers_polled": len(tels),
                "actions": actions,
            }
        finally:
            self._tick_lock.release()

    def _find_preemption_victim(
        self,
        pool_nodes: List[Dict[str, Any]],
        running_all: List[Dict[str, Any]],
        proj_alloc: Dict[str, Dict[str, Any]],
        req_gpu: float,
        req_vram: float,
        sharing_mode: str,
        exclude_project: str,
    ) -> Optional[Dict[str, Any]]:
        pool_names = {t["node_name"] for t in pool_nodes}
        candidates: List[Dict[str, Any]] = []
        for rw in running_all:
            if not rw.get("preemptible"):
                continue
            if rw["project_id"] == exclude_project:
                continue
            if rw.get("node_name") not in pool_names:
                continue
            v_proj = proj_alloc.get(rw["project_id"]) or {}
            if float(v_proj.get("allocated_gpus") or 0.0) <= float(v_proj.get("deserved_gpus") or 0.0) + 1e-4:
                continue
            candidates.append(rw)
        # Evict lowest-priority (training), newest, largest borrowing job first
        candidates.sort(key=lambda w: (-_KIND_PRIORITY.get(w["kind"], 0), -float(w.get("gpu_fraction") or 0.0), -int(w.get("started_at") or 0)))
        for cand in candidates:
            node_tel = next((t for t in pool_nodes if t["node_name"] == cand["node_name"]), None)
            if not node_tel:
                continue
            hypothetical = [rw for rw in running_all if rw["node_name"] == cand["node_name"] and rw["id"] != cand["id"]]
            if self._find_gpus_on_node(node_tel, hypothetical, req_gpu, req_vram, sharing_mode) is not None:
                return cand
        return None

    def _preempt_workload(self, victim: Dict[str, Any], reason: str) -> None:
        vid = victim["id"]
        if victim.get("container_id") and victim.get("worker_url"):
            try:
                self._worker_request(victim["worker_url"], "POST", f"/containers/{victim['container_id']}/stop", body={"timeout_sec": 15, "remove": False})
            except Exception as exc:
                logger.warning("Preempt stop warning for %s: %s", vid, exc)
        self._deregister_litellm(victim)
        self.store.update_workload(vid, {
            "status": "QUEUED",
            "status_reason": reason,
            "assigned_gpus": [],
            "host_port": 0,
            "litellm_model_id": "",
            "preemption_count": int(victim.get("preemption_count") or 0) + 1,
        })
        self.store.record_event(vid, "PREEMPTED", f"Preempted cleanly (SIGTERM checkpoint) and re-queued: {reason}")
        self.emit_siem_event("WORKLOAD_PREEMPTED", "scheduler", {"workload_id": vid, "reason": reason})

    def start_background_loop(self) -> threading.Thread:
        def _loop() -> None:
            logger.info("Workloads scheduler loop started (interval=%ds)", self.poll_interval_sec)
            while not self._stop_event.is_set():
                try:
                    self.tick()
                except Exception:
                    logger.exception("Scheduler tick error")
                self._stop_event.wait(self.poll_interval_sec)

        t = threading.Thread(target=_loop, daemon=True, name="sarrera-wl-scheduler")
        t.start()
        return t

    def stop(self) -> None:
        self._stop_event.set()
