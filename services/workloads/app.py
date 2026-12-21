"""Sarrera Zero-K8s Workloads Control Plane HTTP Service (`ai-workloads`, port 8005)."""

from __future__ import annotations

import json
import logging
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import parse_qs, urlparse

from scheduler import WorkloadsScheduler
from workloads_engine import DEFAULT_DB_PATH, VERSION, WorkloadError, WorkloadsStore
from ws_proxy import build_upstream_path, proxy_http

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")
logger = logging.getLogger("sarrera.workloads.http")

PORT = int(os.environ.get("PORT", "8005"))
POLL_INTERVAL = int(os.environ.get("SCHEDULER_POLL_SECONDS", "5"))


def _extract_identity(headers: Any) -> Tuple[str, str, List[str]]:
    email = (headers.get("X-User-Email") or "").strip()
    name = (headers.get("X-User-Name") or "").strip()
    role = (headers.get("X-User-Role") or "").strip().lower()
    raw_groups = (headers.get("X-User-Groups") or "").strip()
    actor = email or name or "admin"
    groups = [g.strip() for g in raw_groups.split(",") if g.strip()] if raw_groups else []
    if not email and not name and not role:
        role = "admin"
    if role == "admin" and "admin" not in groups:
        groups.append("admin")
    return actor, role or "user", groups


def make_handler(store: WorkloadsStore, scheduler: WorkloadsScheduler):
    class WorkloadsHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args: Any) -> None:
            logger.info("%s - %s", self.client_address[0], format % args)

        def _send_json(self, status: int, data: Any) -> None:
            body = json.dumps(data, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _read_json(self) -> Dict[str, Any]:
            length = int(self.headers.get("Content-Length") or "0")
            if length <= 0:
                return {}
            if length > 4 * 1024 * 1024:
                raise WorkloadError("Body exceeds 4 MiB limit", status=413)
            raw = self.rfile.read(length)
            try:
                parsed = json.loads(raw.decode("utf-8"))
            except Exception:
                raise WorkloadError("Invalid JSON body", status=400)
            if not isinstance(parsed, dict):
                raise WorkloadError("JSON payload must be an object", status=400)
            return parsed

        def _handle_ws_proxy(self) -> bool:
            if not self.path.startswith("/ws/"):
                return False
            parts = self.path[4:].split("/", 1)
            wid = parts[0].split("?", 1)[0].strip()
            if not wid:
                self._send_json(400, {"error": "Missing workspace ID"})
                return True
            wl = store.get_workload(wid)
            if not wl:
                self._send_json(404, {"error": "Workspace not found"})
                return True
            actor, role, groups = _extract_identity(self.headers)
            if not store.can_access_workload(actor, role, groups, wl):
                scheduler.emit_siem_event("WORKSPACE_ACCESS_DENIED", actor, {"workload_id": wid, "owner": wl["owner"]})
                self._send_json(403, {"error": "Forbidden: you do not have access to this workspace"})
                return True
            if wl["status"] != "RUNNING":
                self._send_json(409, {"error": f"Workspace is {wl['status']}, not RUNNING", "status": wl["status"]})
                return True
            store.touch_activity(wid)
            upstream_path = build_upstream_path(wid, self.path, bool(wl.get("preserve_base_path")))
            proxy_http(self, wl, upstream_path, actor)
            return True

        def do_OPTIONS(self) -> None:
            self.send_response(204)
            self.send_header("Allow", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_PUT(self) -> None:
            if not self._handle_ws_proxy():
                self._send_json(404, {"error": "Not found"})

        def do_PATCH(self) -> None:
            if not self._handle_ws_proxy():
                self._send_json(404, {"error": "Not found"})

        def do_DELETE(self) -> None:
            if not self._handle_ws_proxy():
                self._send_json(404, {"error": "Not found"})

        def do_GET(self) -> None:
            if self._handle_ws_proxy():
                return
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/") or "/"
            qs = parse_qs(parsed.query)
            actor, role, groups = _extract_identity(self.headers)
            try:
                if path in ("/health", "/"):
                    return self._send_json(200, {
                        "status": "ok",
                        "service": "sarrera-workloads",
                        "version": VERSION,
                        "zero_k8s": True,
                    })

                if path == "/overview" or path == "/status":
                    tels = scheduler.get_cached_telemetry(refresh=(qs.get("refresh") == ["1"]))
                    proj_alloc = scheduler.compute_project_allocations()
                    all_wls = store.list_workloads()
                    visible_wls = [w for w in all_wls if store.can_access_workload(actor, role, groups, w)]
                    total_gpus = sum(int(t.get("gpu_count") or 0) for t in tels if t.get("reachable"))
                    emulated_gpus = sum(1 for t in tels if t.get("reachable") for g in (t.get("gpus") or []) if g.get("emulated"))
                    total_vram_mb = sum(int(g.get("vram_total_mb") or 0) for t in tels if t.get("reachable") for g in (t.get("gpus") or []))
                    used_vram_mb = sum(int(g.get("vram_used_mb") or 0) for t in tels if t.get("reachable") for g in (t.get("gpus") or []))
                    counts: Dict[str, int] = {}
                    for w in visible_wls:
                        counts[w["status"]] = counts.get(w["status"], 0) + 1
                    return self._send_json(200, {
                        "timestamp": int(time.time()),
                        "version": VERSION,
                        "zero_k8s": True,
                        "workers_total": len(tels),
                        "workers_online": sum(1 for t in tels if t.get("reachable")),
                        "gpus_total": total_gpus,
                        "gpus_emulated": emulated_gpus,
                        "vram_total_gb": round(total_vram_mb / 1024.0, 2),
                        "vram_used_gb": round(used_vram_mb / 1024.0, 2),
                        "workloads_total": len(visible_wls),
                        "status_counts": counts,
                        "projects": list(proj_alloc.values()),
                    })

                if path == "/projects":
                    return self._send_json(200, {"projects": list(scheduler.compute_project_allocations().values())})
                if path == "/environments":
                    return self._send_json(200, {"environments": store.list_environments()})
                if path == "/compute-profiles":
                    return self._send_json(200, {"compute_profiles": store.list_compute_profiles()})
                if path == "/data-sources":
                    return self._send_json(200, {"data_sources": store.list_data_sources()})
                if path == "/templates":
                    return self._send_json(200, {"templates": store.list_templates()})
                if path == "/workers":
                    return self._send_json(200, {"workers": store.list_workers()})
                if path == "/workers/telemetry":
                    refresh = qs.get("refresh") == ["1"]
                    return self._send_json(200, {"workers": scheduler.get_cached_telemetry(refresh=refresh)})

                if path == "/workloads":
                    kind = (qs.get("type") or qs.get("kind") or [None])[0]
                    project_id = (qs.get("project_id") or [None])[0]
                    status = (qs.get("status") or [None])[0]
                    mine_only = qs.get("mine") == ["1"]
                    items = store.list_workloads(kind=kind, project_id=project_id, status=status)
                    filtered = [
                        w for w in items
                        if store.can_access_workload(actor, role, groups, w)
                        and (not mine_only or w["owner"].lower() == actor.lower())
                    ]
                    return self._send_json(200, {"workloads": filtered})

                parts = [p for p in path.split("/") if p]
                if len(parts) >= 2 and parts[0] == "workloads":
                    wid = parts[1]
                    wl = store.get_workload(wid)
                    if not wl:
                        return self._send_json(404, {"error": "Workload not found"})
                    if not store.can_access_workload(actor, role, groups, wl):
                        return self._send_json(403, {"error": "Forbidden"})
                    if len(parts) == 2:
                        return self._send_json(200, {"workload": wl, "events": store.list_events(wid, limit=50)})
                    if len(parts) == 3 and parts[2] == "events":
                        return self._send_json(200, {"workload_id": wid, "events": store.list_events(wid, limit=200)})
                    if len(parts) == 3 and parts[2] == "logs":
                        tail = int((qs.get("tail") or ["200"])[0])
                        logs = scheduler.get_workload_logs(wid, tail=tail)
                        return self._send_json(200, {"workload_id": wid, "logs": logs})

                return self._send_json(404, {"error": f"Unknown endpoint: {path}"})
            except WorkloadError as exc:
                return self._send_json(exc.status, {"error": exc.message, **exc.payload})
            except Exception as exc:
                logger.exception("GET error")
                return self._send_json(500, {"error": str(exc)})

        def do_POST(self) -> None:
            if self._handle_ws_proxy():
                return
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/") or "/"
            actor, role, groups = _extract_identity(self.headers)
            try:
                body = self._read_json()

                if path == "/scheduler/tick":
                    return self._send_json(200, scheduler.tick())

                # Admin CRUD endpoints
                if path == "/projects":
                    return self._send_json(200, {"project": store.upsert_project(body)})
                if path == "/projects/delete":
                    ok = store.delete_project(str(body.get("id") or ""))
                    return self._send_json(200 if ok else 404, {"deleted": ok})
                if path == "/environments":
                    return self._send_json(200, {"environment": store.upsert_environment(body)})
                if path == "/environments/delete":
                    ok = store.delete_environment(str(body.get("id") or ""))
                    return self._send_json(200 if ok else 404, {"deleted": ok})
                if path == "/compute-profiles":
                    return self._send_json(200, {"compute_profile": store.upsert_compute_profile(body)})
                if path == "/compute-profiles/delete":
                    ok = store.delete_compute_profile(str(body.get("id") or ""))
                    return self._send_json(200 if ok else 404, {"deleted": ok})
                if path == "/data-sources":
                    return self._send_json(200, {"data_source": store.upsert_data_source(body)})
                if path == "/data-sources/delete":
                    ok = store.delete_data_source(str(body.get("id") or ""))
                    return self._send_json(200 if ok else 404, {"deleted": ok})
                if path == "/templates":
                    return self._send_json(200, {"template": store.upsert_template(body)})
                if path == "/templates/delete":
                    ok = store.delete_template(str(body.get("id") or ""))
                    return self._send_json(200 if ok else 404, {"deleted": ok})
                if path == "/workers":
                    w = store.upsert_worker(
                        str(body.get("node_name") or ""),
                        str(body.get("worker_url") or ""),
                        str(body.get("pool_id") or "pool-gpu-premium"),
                        str(body.get("role") or "gpu-worker"),
                        bool(body.get("enabled", True)),
                    )
                    return self._send_json(200, {"worker": w})
                if path == "/workers/delete":
                    ok = store.delete_worker(str(body.get("node_name") or ""))
                    return self._send_json(200 if ok else 404, {"deleted": ok})

                if path == "/workloads":
                    wl = store.submit_workload(body, actor=actor, group_id=(groups[0] if groups else "default"))
                    scheduler.emit_siem_event("WORKLOAD_SUBMITTED", actor, {"workload_id": wl["id"], "kind": wl["kind"], "project_id": wl["project_id"]})
                    if body.get("schedule_now", True):
                        threading.Thread(target=scheduler.tick, daemon=True).start()
                    return self._send_json(201, {"workload": wl})

                parts = [p for p in path.split("/") if p]
                if len(parts) == 3 and parts[0] == "workloads":
                    wid, action = parts[1], parts[2]
                    wl = store.get_workload(wid)
                    if not wl:
                        return self._send_json(404, {"error": "Workload not found"})
                    if not store.can_access_workload(actor, role, groups, wl):
                        return self._send_json(403, {"error": "Forbidden"})
                    if action == "pause":
                        return self._send_json(200, {"workload": scheduler.pause_workload(wid, actor=actor)})
                    if action == "resume":
                        res = scheduler.resume_workload(wid, actor=actor)
                        threading.Thread(target=scheduler.tick, daemon=True).start()
                        return self._send_json(200, {"workload": res})
                    if action == "stop":
                        return self._send_json(200, {"workload": scheduler.stop_workload(wid, actor=actor)})
                    if action == "delete":
                        ok = scheduler.delete_workload(wid, actor=actor, remove_volume=bool(body.get("remove_volume", True)))
                        return self._send_json(200 if ok else 404, {"deleted": ok})

                return self._send_json(404, {"error": f"Unknown endpoint: {path}"})
            except WorkloadError as exc:
                return self._send_json(exc.status, {"error": exc.message, **exc.payload})
            except ValueError as exc:
                return self._send_json(400, {"error": str(exc)})
            except Exception as exc:
                logger.exception("POST error")
                return self._send_json(500, {"error": str(exc)})

    return WorkloadsHandler


def main() -> None:
    store = WorkloadsStore(DEFAULT_DB_PATH)
    scheduler = WorkloadsScheduler(store, poll_interval_sec=POLL_INTERVAL)
    scheduler.start_background_loop()
    server = ThreadingHTTPServer(("0.0.0.0", PORT), make_handler(store, scheduler))
    logger.info("Sarrera Workloads Control Plane v%s listening on :%d (db=%s)", VERSION, PORT, store.db_path)
    try:
        server.serve_forever()
    finally:
        scheduler.stop()


if __name__ == "__main__":
    main()
