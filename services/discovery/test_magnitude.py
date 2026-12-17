"""Unit & HTTP integration tests for native Magnitude inference backend discovery."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(__file__))
import app as disc_app  # noqa: E402
import router_engine as re_mod  # noqa: E402


class MagnitudeIntegrationTests(unittest.TestCase):
    def setUp(self):
        self._hosts_tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".json")
        self._hosts_tmp.close()
        os.unlink(self._hosts_tmp.name)
        self._router_tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".json")
        self._router_tmp.close()
        os.unlink(self._router_tmp.name)

        self._orig_hosts_file = disc_app.CUSTOM_HOSTS_FILE
        self._orig_litellm_host = disc_app.LITELLM_HOST
        self._orig_router_file = re_mod.ROUTER_CONFIG_FILE

        disc_app.CUSTOM_HOSTS_FILE = self._hosts_tmp.name
        re_mod.ROUTER_CONFIG_FILE = self._router_tmp.name
        re_mod.clear_router_history(reset_counters=True)
        with disc_app._INVENTORY_LOCK:
            disc_app._INVENTORY_CACHE["timestamp"] = 0.0
            disc_app._INVENTORY_CACHE["data"] = None

    def tearDown(self):
        disc_app.CUSTOM_HOSTS_FILE = self._orig_hosts_file
        disc_app.LITELLM_HOST = self._orig_litellm_host
        re_mod.ROUTER_CONFIG_FILE = self._orig_router_file
        for p in (self._hosts_tmp.name, self._router_tmp.name):
            if os.path.exists(p):
                os.unlink(p)

    # 1. Engine detection & URL normalization
    def test_detect_and_normalize_magnitude_vs_ollama(self):
        self.assertEqual(disc_app.detect_node_engine("http://192.168.252.60:10100"), "magnitude")
        self.assertEqual(disc_app.detect_node_engine("http://192.168.252.60:9000/inference/v1"), "magnitude")
        self.assertEqual(disc_app.detect_node_engine("http://192.168.252.60", "magnitude"), "magnitude")
        self.assertEqual(disc_app.detect_node_engine("http://192.168.252.47:11434"), "ollama")

        self.assertEqual(
            disc_app.normalize_api_base("192.168.252.60:10100"),
            "http://192.168.252.60:10100/inference/v1",
        )
        self.assertEqual(
            disc_app.normalize_api_base("http://192.168.252.60", engine="magnitude"),
            "http://192.168.252.60:10100/inference/v1",
        )
        self.assertEqual(
            disc_app.normalize_api_base("http://192.168.252.47"),
            "http://192.168.252.47:11434",
        )

    # 2. Live HTTP probe, registration, inventory & Smart Router KV-Sticky integration
    def test_probe_magnitude_node_and_inventory_http(self):
        class FakeMagnitude(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                if self.path == "/inference/v1/models":
                    body = json.dumps({
                        "object": "list",
                        "version": "0.3.25",
                        "data": [
                            {
                                "id": "qwen3-coder-30b-a3b",
                                "object": "model",
                                "owned_by": "magnitude",
                                "size_bytes": 16500000000,
                                "parameter_size": "30B-A3B",
                                "quantization_level": "Q4_K_M",
                            }
                        ],
                    }).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("X-Magnitude-Version", "0.3.25")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()

        class FakeLiteLLM(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                if self.path == "/model/info":
                    body = json.dumps({
                        "data": [
                            {
                                "model_name": "magnitude-coder",
                                "litellm_params": {
                                    "model": "openai/qwen3-coder-30b-a3b",
                                    "api_base": f"http://127.0.0.1:{mag_port}/inference/v1",
                                    "rpm": 120,
                                },
                                "model_info": {"id": "litellm-mag-1"},
                            }
                        ]
                    }).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()

        mag_srv = ThreadingHTTPServer(("127.0.0.1", 0), FakeMagnitude)
        mag_port = mag_srv.server_port
        litellm_srv = ThreadingHTTPServer(("127.0.0.1", 0), FakeLiteLLM)
        disc_srv = ThreadingHTTPServer(("127.0.0.1", 0), disc_app.PrometheusDiscoveryHandler)
        for s in (mag_srv, litellm_srv, disc_srv):
            threading.Thread(target=s.serve_forever, daemon=True).start()

        disc_app.LITELLM_HOST = f"http://127.0.0.1:{litellm_srv.server_port}"
        try:
            mag_url = f"http://127.0.0.1:{mag_port}/inference/v1"
            probe = disc_app.probe_magnitude_node(mag_url)
            self.assertTrue(probe["reachable"])
            self.assertEqual(probe["engine"], "magnitude")
            self.assertEqual(probe["version"], "0.3.25")
            self.assertIn("qwen3-coder-30b-a3b", probe["models"])
            self.assertEqual(probe["capabilities"]["tiered_memory"], "GPU+RAM+NVMe")
            self.assertTrue(probe["capabilities"]["shared_prefix_cache"])

            # Register host via HTTP using external test hostname alias mapped to FakeLiteLLM route
            # First test direct GET /ping?url=...&engine=magnitude
            with urllib.request.urlopen(
                f"http://127.0.0.1:{disc_srv.server_port}/ping?url={mag_url}&engine=magnitude",
                timeout=5,
            ) as r:
                ping_res = json.loads(r.read().decode("utf-8"))
                self.assertTrue(ping_res["reachable"])
                self.assertEqual(ping_res["engine"], "magnitude")

            # Register host pointing to fake Magnitude port on localhost-free IP name via env/POST
            reg_req = urllib.request.Request(
                f"http://127.0.0.1:{disc_srv.server_port}/hosts",
                data=json.dumps({
                    "node_name": "mac-studio-mag",
                    "api_base": f"http://127.0.0.1:{mag_port}/inference/v1",
                    "role": "magnitude-worker",
                    "engine": "magnitude",
                }).encode("utf-8"),
                method="POST",
                headers={"Content-Type": "application/json"},
            )
            with urllib.request.urlopen(reg_req, timeout=5) as r:
                reg_res = json.loads(r.read().decode("utf-8"))
                self.assertEqual(reg_res["engine"], "magnitude")
                self.assertTrue(reg_res["probe"]["reachable"])

            # Smart Model Router matches openai/qwen3-coder-30b-a3b with synthetic inventory host
            inv_hosts = [{
                "host": "10.0.0.88",
                "node_name": "mac-studio-mag",
                "engine": "magnitude",
                "reachable": True,
                "models": probe["models"],
                "running_models": probe["running_models"],
                "litellm_routes": [{"model_name": "magnitude-coder", "backend_model": "qwen3-coder-30b-a3b"}],
            }]
            re_mod.save_router_config({"enabled": True, "routing_mode": "auto_only", "kv_sticky_routing": True})
            route_res = re_mod.route_inference_request(
                body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Refactoriza este pipeline asyncio en Rust"}]},
                requested_model="sarrera-auto",
                tier_id="tier-premium",
                litellm_models=[{
                    "model_name": "magnitude-coder",
                    "litellm_params": {"model": "openai/qwen3-coder-30b-a3b", "rpm": 120},
                }],
                inv_hosts=inv_hosts,
                session_id="thr_mag_1",
            )
            self.assertEqual(route_res["selected_model"], "magnitude-coder")
            self.assertEqual(route_res["best_node_name"], "mac-studio-mag")
        finally:
            for s in (disc_srv, litellm_srv, mag_srv):
                s.shutdown()
                s.server_close()

    # 3. /hosts/pull & /hosts/delete-model return clear guidance for Magnitude nodes
    def test_magnitude_pull_and_delete_return_helpful_400(self):
        disc_srv = ThreadingHTTPServer(("127.0.0.1", 0), disc_app.PrometheusDiscoveryHandler)
        threading.Thread(target=disc_srv.serve_forever, daemon=True).start()
        try:
            for ep in ("/hosts/pull", "/hosts/delete-model"):
                req = urllib.request.Request(
                    f"http://127.0.0.1:{disc_srv.server_port}{ep}",
                    data=json.dumps({
                        "api_base": "http://192.168.252.60:10100/inference/v1",
                        "model": "qwen3-coder-30b-a3b",
                    }).encode("utf-8"),
                    method="POST",
                    headers={"Content-Type": "application/json"},
                )
                with self.assertRaises(urllib.error.HTTPError) as ctx:
                    urllib.request.urlopen(req, timeout=5)
                self.assertEqual(ctx.exception.code, 400)
                err_payload = json.loads(ctx.exception.read().decode("utf-8"))
                self.assertEqual(err_payload.get("engine"), "magnitude")
                self.assertIn("magnitude", err_payload.get("error", "").lower())
        finally:
            disc_srv.shutdown()
            disc_srv.server_close()


if __name__ == "__main__":
    unittest.main()
