"""Integration & unit tests for Sarrera Workloads Control Plane, Scheduler & WS Proxy."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
WORKER_DIR = os.path.abspath(os.path.join(THIS_DIR, "..", "worker-agent"))
sys.path.insert(0, THIS_DIR)
sys.path.append(WORKER_DIR)

import importlib.util
from app import make_handler as make_wl_handler
from scheduler import WorkloadsScheduler
from workloads_engine import WorkloadsStore
from docker_unix import InMemoryMockDocker

# Load worker-agent's app module cleanly without colliding with workloads/app.py
_spec = importlib.util.spec_from_file_location("worker_agent_app", os.path.join(WORKER_DIR, "app.py"))
_worker_mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_worker_mod)


class MockLiteLLMHandler(BaseHTTPRequestHandler):
    calls = []

    def log_message(self, fmt, *args):
        pass

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or "0")
        body = json.loads(self.rfile.read(n) or b"{}")
        MockLiteLLMHandler.calls.append((self.path, body))
        resp = json.dumps({"model_info": {"id": "litellm-id-123"}}).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)


class MockWorkspaceServer(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        body = f"workspace-ok path={self.path} user={self.headers.get('X-User-Email')}".encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class WorkloadsControlPlaneTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.db_path = os.path.join(self.tmp.name, "wl.db")
        MockLiteLLMHandler.calls = []

        # Start mock worker agent with 1 emulated 24GB MPS GPU
        self.mock_docker = InMemoryMockDocker()
        self.worker_app = _worker_mod.WorkerAgentApp(
            docker_client=self.mock_docker,
            token="test-worker-tok",
            emulated_spec="1xRTX4090:24GB:mps",
            node_name="emu-node-1",
            node_pool="pool-gpu-premium",
        )
        self.worker_srv = ThreadingHTTPServer(("127.0.0.1", 0), _worker_mod.make_handler(self.worker_app))
        self.worker_port = self.worker_srv.server_address[1]
        threading.Thread(target=self.worker_srv.serve_forever, daemon=True).start()

        # Start mock LiteLLM server
        self.litellm_srv = ThreadingHTTPServer(("127.0.0.1", 0), MockLiteLLMHandler)
        self.litellm_port = self.litellm_srv.server_address[1]
        threading.Thread(target=self.litellm_srv.serve_forever, daemon=True).start()

        # Start workloads control plane
        self.store = WorkloadsStore(self.db_path)
        self.store.upsert_worker("emu-node-1", f"http://127.0.0.1:{self.worker_port}", "pool-gpu-premium", "gpu-worker")
        self.scheduler = WorkloadsScheduler(
            self.store,
            worker_token="test-worker-tok",
            litellm_host=f"http://127.0.0.1:{self.litellm_port}",
            litellm_master_key="sk-test-master",
            discovery_host="",
            auth_host="",
            poll_interval_sec=60,
        )
        self.wl_srv = ThreadingHTTPServer(("127.0.0.1", 0), make_wl_handler(self.store, self.scheduler))
        self.wl_port = self.wl_srv.server_address[1]
        threading.Thread(target=self.wl_srv.serve_forever, daemon=True).start()

    def tearDown(self) -> None:
        self.wl_srv.shutdown(); self.wl_srv.server_close()
        self.worker_srv.shutdown(); self.worker_srv.server_close()
        self.litellm_srv.shutdown(); self.litellm_srv.server_close()
        self.tmp.cleanup()

    def _call(self, method: str, path: str, body=None, user_email="alice@sarrera.local", role="user", groups="research"):
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.wl_port}{path}",
            data=data,
            method=method,
            headers={
                "Content-Type": "application/json",
                "X-User-Email": user_email,
                "X-User-Role": role,
                "X-User-Groups": groups,
            },
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            raw = resp.read().decode("utf-8")
            try:
                return resp.status, json.loads(raw)
            except Exception:
                return resp.status, raw

    def test_fractional_gpu_bin_packing_pause_resume(self) -> None:
        # Two 0.5 GPU workspaces fit on a single 24GB emulated MPS GPU
        _, r1 = self._call("POST", "/workloads", {"name": "ws-1", "template_id": "tpl-quick-lab", "project_id": "proj-ai-research", "schedule_now": False})
        _, r2 = self._call("POST", "/workloads", {"name": "ws-2", "template_id": "tpl-quick-lab", "project_id": "proj-ai-research", "schedule_now": False})
        _, r3 = self._call("POST", "/workloads", {"name": "ws-3", "template_id": "tpl-quick-lab", "project_id": "proj-ml-ops", "schedule_now": False})

        self.scheduler.tick()
        w1 = self.store.get_workload(r1["workload"]["id"])
        w2 = self.store.get_workload(r2["workload"]["id"])
        w3 = self.store.get_workload(r3["workload"]["id"])
        self.assertEqual(w1["status"], "RUNNING")
        self.assertEqual(w2["status"], "RUNNING")
        self.assertTrue(w1["emulated_gpu"])
        self.assertEqual(w3["status"], "QUEUED")
        self.assertIn("waiting_for_gpu_capacity", w3["status_reason"])

        # Pause ws-1 -> frees 0.5 GPU -> next tick schedules ws-3!
        self.scheduler.pause_workload(w1["id"], actor="alice@sarrera.local")
        self.assertEqual(self.store.get_workload(w1["id"])["status"], "PAUSED")
        self.scheduler.tick()
        self.assertEqual(self.store.get_workload(w3["id"])["status"], "RUNNING")

    def test_preemption_for_starved_project(self) -> None:
        # proj-ml-ops borrows full 1.0 GPU with a preemptible training job (limit 2.0, deserved 1.0 -> raise limit to borrow above deserved)
        self.store.upsert_project({"id": "proj-borrower", "name": "Borrower", "deserved_gpus": 0.0, "limit_gpus": 2.0, "over_quota_weight": 1.0})
        self.store.upsert_project({"id": "proj-vip", "name": "VIP", "deserved_gpus": 1.0, "limit_gpus": 2.0, "over_quota_weight": 2.0})

        job = self.store.submit_workload({"name": "borrow-train", "template_id": "tpl-train-lora", "project_id": "proj-borrower", "gpu_fraction": 1.0}, actor="bob@sarrera.local")
        self.scheduler.tick()
        self.assertEqual(self.store.get_workload(job["id"])["status"], "RUNNING")

        # Now VIP submits a workspace within its deserved quota (1.0 GPU)
        ws = self.store.submit_workload({"name": "vip-ws", "template_id": "tpl-quick-lab", "project_id": "proj-vip", "gpu_fraction": 0.5}, actor="vip@sarrera.local")
        self.scheduler.tick()

        job_after = self.store.get_workload(job["id"])
        ws_after = self.store.get_workload(ws["id"])
        self.assertEqual(ws_after["status"], "RUNNING")
        self.assertEqual(job_after["status"], "QUEUED")
        self.assertEqual(job_after["preemption_count"], 1)

    def test_inference_litellm_bridge(self) -> None:
        inf = self.store.submit_workload({"name": "my-llm", "template_id": "tpl-inference-fast", "project_id": "proj-ml-ops", "model_alias": "ft-qwen-demo"}, actor="admin")
        self.scheduler.tick()
        self.assertEqual(self.store.get_workload(inf["id"])["status"], "RUNNING")
        self.assertEqual(MockLiteLLMHandler.calls[0][0], "/model/new")
        self.assertEqual(MockLiteLLMHandler.calls[0][1]["model_name"], "ft-qwen-demo")

        self.scheduler.stop_workload(inf["id"], actor="admin")
        self.assertEqual(MockLiteLLMHandler.calls[-1][0], "/model/delete")

    def test_workspace_proxy_and_rbac_isolation(self) -> None:
        ws_srv = ThreadingHTTPServer(("127.0.0.1", 0), MockWorkspaceServer)
        ws_port = ws_srv.server_address[1]
        threading.Thread(target=ws_srv.serve_forever, daemon=True).start()
        try:
            wl = self.store.submit_workload({"name": "priv-lab", "template_id": "tpl-quick-lab", "project_id": "proj-ai-research"}, actor="alice@sarrera.local")
            self.store.update_workload(wl["id"], {"status": "RUNNING", "worker_host": "127.0.0.1", "host_port": ws_port})

            # Owner allowed
            status, text = self._call("GET", f"/ws/{wl['id']}/api/info", user_email="alice@sarrera.local", role="user", groups="solo-a")
            self.assertEqual(status, 200)
            self.assertIn("workspace-ok path=/api/info user=alice@sarrera.local", text)

            # Different non-admin user forbidden
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                self._call("GET", f"/ws/{wl['id']}/api/info", user_email="eve@sarrera.local", role="user", groups="solo-b")
            self.assertEqual(ctx.exception.code, 403)
        finally:
            ws_srv.shutdown(); ws_srv.server_close()

    def test_idle_auto_pause(self) -> None:
        wl = self.store.submit_workload({"name": "idle-lab", "template_id": "tpl-quick-lab", "project_id": "proj-ai-research", "idle_timeout_min": 1}, actor="alice@sarrera.local")
        self.scheduler.tick()
        self.assertEqual(self.store.get_workload(wl["id"])["status"], "RUNNING")
        self.store.update_workload(wl["id"], {"last_activity_at": int(time.time()) - 120})
        self.scheduler.tick()
        w_after = self.store.get_workload(wl["id"])
        self.assertEqual(w_after["status"], "PAUSED")
        self.assertIn("idle_auto_pause", w_after["status_reason"])


if __name__ == "__main__":
    unittest.main()
