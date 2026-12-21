from __future__ import annotations

import json
import threading
import unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

import server as mcp_srv


class _MockSarreraBackend(BaseHTTPRequestHandler):
    def _send(self, code: int, obj):
        raw = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if self.path.startswith("/analytics/cluster-health"):
            return self._send(200, {"verdict": "HEALTHY", "dominant_blocker": "none"})
        if self.path.startswith("/analytics/quota-fairness"):
            return self._send(200, {"total_reclaimable_slots": 2, "pools": []})
        if self.path.startswith("/analytics/efficiency"):
            return self._send(200, {"idle_vram_gb": 12.5, "idle_models_count": 1})
        if self.path.startswith("/overview"):
            return self._send(200, {"gpus_total": 2, "gpus_emulated": 2, "zero_k8s": True})
        if self.path.startswith("/workloads"):
            return self._send(200, {"workloads": []})
        return self._send(404, {"error": "not found"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length).decode("utf-8") or "{}")
        if self.path == "/models/size-estimate":
            return self._send(200, {"model_name": body.get("model_name"), "breakdown_gb": {"total_vram_gb": 42.1}})
        if self.path == "/auth/reports":
            return self._send(202, {"report": {"id": "rpt_test", "status": "pending"}})
        return self._send(404, {"error": "not found"})

    def log_message(self, format, *args):
        return


class MCPServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mock = HTTPServer(("127.0.0.1", 0), _MockSarreraBackend)
        cls.mock_port = cls.mock.server_address[1]
        cls.mock_thread = threading.Thread(target=cls.mock.serve_forever, daemon=True)
        cls.mock_thread.start()
        cls.mock_url = f"http://127.0.0.1:{cls.mock_port}"

    @classmethod
    def tearDownClass(cls):
        cls.mock.shutdown()
        cls.mock.server_close()

    def _client(self):
        return mcp_srv.SarreraClient(
            discovery_url=self.mock_url,
            auth_url=self.mock_url,
            agents_url=self.mock_url,
            workloads_url=self.mock_url,
            default_token="sarrera_sa_test",
        )

    def test_readonly_default_vs_write_tools(self):
        ro = mcp_srv.MCPServerCore(self._client(), allow_write_tools=False)
        init_resp = ro.handle_jsonrpc({"jsonrpc": "2.0", "id": 1, "method": "initialize"})
        self.assertEqual(init_resp["result"]["serverInfo"]["name"], "sarrera-mcp-server")
        self.assertEqual(init_resp["result"]["serverInfo"]["version"], mcp_srv.VERSION)

        list_ro = ro.handle_jsonrpc({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        self.assertEqual(len(list_ro["result"]["tools"]), 15)
        ro_names = {t["name"] for t in list_ro["result"]["tools"]}
        self.assertNotIn("create_consumption_report", ro_names)
        self.assertNotIn("control_workload", ro_names)

        # Write tool rejected in read-only mode
        deny = ro.handle_jsonrpc({
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": {"name": "create_consumption_report", "arguments": {"name": "r1", "report_type": "token_consumption"}},
        })
        self.assertIn("error", deny)

        # Write mode exposes all 19 tools
        rw = mcp_srv.MCPServerCore(self._client(), allow_write_tools=True)
        list_rw = rw.handle_jsonrpc({"jsonrpc": "2.0", "id": 4, "method": "tools/list"})
        self.assertEqual(len(list_rw["result"]["tools"]), 19)

    def test_read_tool_calls_and_http_transport(self):
        ro = mcp_srv.MCPServerCore(self._client(), allow_write_tools=False)
        for tool_name, args, expected_key in [
            ("get_cluster_health_summary", {}, "verdict"),
            ("audit_quota_fairness", {}, "total_reclaimable_slots"),
            ("get_vram_utilization_overview", {"idle_threshold_sec": 300}, "idle_vram_gb"),
            ("estimate_model_vram", {"model_name": "llama3.3:70b"}, "breakdown_gb"),
            ("get_workloads_gpu_overview", {}, "gpus_emulated"),
            ("list_workloads", {}, "workloads"),
        ]:
            resp = ro.handle_jsonrpc({
                "jsonrpc": "2.0",
                "id": 10,
                "method": "tools/call",
                "params": {"name": tool_name, "arguments": args},
            })
            self.assertFalse(resp["result"]["isError"])
            payload = json.loads(resp["result"]["content"][0]["text"])
            self.assertIn(expected_key, payload)

        # HTTP transport smoke check
        http_srv = mcp_srv.create_http_server(ro, listen_port=0, host="127.0.0.1")
        h_port = http_srv.server_address[1]
        ht = threading.Thread(target=http_srv.serve_forever, daemon=True)
        ht.start()
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{h_port}/health", timeout=3) as r:
                health = json.loads(r.read().decode("utf-8"))
                self.assertEqual(health["status"], "ok")
                self.assertEqual(health["tools_count"], 15)
                self.assertFalse(health["allow_write_tools"])

            req = urllib.request.Request(
                f"http://127.0.0.1:{h_port}/mcp",
                data=json.dumps({"jsonrpc": "2.0", "id": 99, "method": "tools/list"}).encode("utf-8"),
                method="POST",
                headers={"Content-Type": "application/json", "Authorization": "Bearer sarrera_sa_test"},
            )
            with urllib.request.urlopen(req, timeout=3) as r:
                res = json.loads(r.read().decode("utf-8"))
                self.assertEqual(len(res["result"]["tools"]), 15)
        finally:
            http_srv.shutdown()
            http_srv.server_close()


if __name__ == "__main__":
    unittest.main()
