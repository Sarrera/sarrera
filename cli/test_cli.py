"""Unit tests for the Sarrera Zero-K8s CLI (`cli/sarrera_cli.py`)."""

from __future__ import annotations

import json
import os
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sarrera_cli as cli


class _MockWorkloadsAPI(BaseHTTPRequestHandler):
    seen = []

    def log_message(self, fmt, *args):
        pass

    def _reply(self, code: int, obj):
        raw = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        self.seen.append(("GET", self.path, self.headers.get("Authorization")))
        if "/overview" in self.path:
            return self._reply(200, {"gpus_total": 2, "gpus_emulated": 2})
        if "/workers/telemetry" in self.path:
            return self._reply(200, {"workers": [{"node_name": "n2", "reachable": True, "emulated_gpu_mode": True, "pool_id": "pool-gpu-premium", "gpus": []}]})
        if "/workloads" in self.path and "/logs" in self.path:
            return self._reply(200, {"logs": "hello-log"})
        if "/workloads" in self.path:
            return self._reply(200, {"workloads": [{"id": "wl-wo-1", "name": "lab1", "kind": "workspace", "status": "RUNNING", "gpu_fraction": 0.5, "vram_gb": 12, "emulated_gpu": True, "node_name": "n2", "status_reason": "running"}]})
        return self._reply(200, {"projects": [], "templates": []})

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or "0")
        body = json.loads(self.rfile.read(n) or b"{}")
        self.seen.append(("POST", self.path, body))
        if self.path.endswith("/workloads"):
            return self._reply(201, {"workload": {"id": "wl-wo-new", "name": body.get("name"), "status": "QUEUED"}})
        return self._reply(200, {"status": "ok"})


class SarreraCLITests(unittest.TestCase):
    def setUp(self) -> None:
        _MockWorkloadsAPI.seen = []
        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), _MockWorkloadsAPI)
        self.port = self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.port}"

    def tearDown(self) -> None:
        self.srv.shutdown()
        self.srv.server_close()

    def test_workspace_submit_list_pause_logs(self) -> None:
        self.assertEqual(cli.main(["--url", self.url, "--token", "sarrera_sa_abc", "workspace", "submit", "nb1", "-p", "proj-ai-research", "--template", "tpl-quick-lab", "--gpu", "0.5"]), 0)
        self.assertEqual(cli.main(["--url", self.url, "--token", "sarrera_sa_abc", "workspace", "list"]), 0)
        self.assertEqual(cli.main(["--url", self.url, "--token", "sarrera_sa_abc", "workspace", "logs", "wl-wo-1"]), 0)
        self.assertEqual(cli.main(["--url", self.url, "--token", "sarrera_sa_abc", "workspace", "pause", "wl-wo-1"]), 0)
        self.assertEqual(cli.main(["--url", self.url, "--token", "sarrera_sa_abc", "gpu", "status"]), 0)

        post_submit = next(item for item in _MockWorkloadsAPI.seen if item[0] == "POST" and item[1].endswith("/workloads"))
        self.assertEqual(post_submit[2]["name"], "nb1")
        self.assertEqual(post_submit[2]["gpu_fraction"], 0.5)
        self.assertEqual(post_submit[2]["template_id"], "tpl-quick-lab")

    def test_training_submit_with_command(self) -> None:
        rc = cli.main(["--url", self.url, "training", "submit", "ft-1", "-p", "proj-ml-ops", "-i", "python:3.12-alpine", "--gpu", "1", "--", "python", "train.py"])
        self.assertEqual(rc, 0)
        post = _MockWorkloadsAPI.seen[-1][2]
        self.assertEqual(post["kind"], "training")
        self.assertEqual(post["command"], ["python", "train.py"])


if __name__ == "__main__":
    unittest.main()
