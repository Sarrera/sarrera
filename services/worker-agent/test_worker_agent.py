"""Unit tests for Sarrera Worker Node Agent & GPU Emulation."""

from __future__ import annotations

import json
import os
import sys
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from app import WorkerAgentApp, build_hardened_container_config, make_handler
from docker_unix import InMemoryMockDocker
from gpu_telemetry import parse_emulated_gpus_spec, probe_gpus


class WorkerAgentUnitTests(unittest.TestCase):
    def test_parse_emulated_gpus_specs(self) -> None:
        mps = parse_emulated_gpus_spec("2xRTX4090:24GB:mps", host_name="sarrera-node-2")
        self.assertEqual(len(mps), 2)
        self.assertEqual(mps[0]["vram_total_mb"], 24 * 1024)
        self.assertTrue(mps[0]["emulated"])
        self.assertEqual(mps[0]["sharing_mode"], "mps_soft_fraction")
        self.assertTrue(mps[0]["mps_enabled"])

        mig = parse_emulated_gpus_spec("1xA100:80GB:mig", host_name="node-a")
        self.assertEqual(len(mig), 1)
        self.assertEqual(mig[0]["sharing_mode"], "mig")
        self.assertTrue(mig[0]["mig_enabled"])

        excl = parse_emulated_gpus_spec("1xL4:16GB:exclusive", host_name="node-b")
        self.assertEqual(excl[0]["sharing_mode"], "exclusive")

        self.assertEqual(parse_emulated_gpus_spec("", host_name="cpu-node"), [])
        self.assertEqual(parse_emulated_gpus_spec("cpu_only", host_name="cpu-node"), [])

    def test_emulated_vram_accounting_from_containers(self) -> None:
        managed = [
            {
                "Id": "cid1",
                "State": "running",
                "Labels": {
                    "sarrera.workload.id": "wl-1",
                    "sarrera.workload.name": "nb-1",
                    "sarrera.project.id": "proj-a",
                    "sarrera.gpu.ids": "gpu-emu-0",
                    "sarrera.gpu.fraction": "0.5",
                    "sarrera.gpu.vram_mb": "12288",
                },
            },
            {
                "Id": "cid2",
                "State": "exited",  # Must NOT consume VRAM
                "Labels": {
                    "sarrera.workload.id": "wl-2",
                    "sarrera.gpu.ids": "gpu-emu-0",
                    "sarrera.gpu.fraction": "0.5",
                    "sarrera.gpu.vram_mb": "12288",
                },
            },
        ]
        gpus, emulated = probe_gpus(managed_containers=managed, emulated_spec="2xRTX4090:24GB:mps", host_name="node2")
        self.assertTrue(emulated)
        self.assertEqual(gpus[0]["vram_used_mb"], 12288)
        self.assertEqual(gpus[0]["vram_free_mb"], 12288)
        self.assertAlmostEqual(gpus[0]["allocated_fraction"], 0.5)
        self.assertEqual(gpus[1]["vram_used_mb"], 0)
        self.assertEqual(len(gpus[0]["workloads"]), 1)

    def test_hardened_container_config(self) -> None:
        cfg_emu = build_hardened_container_config({
            "workload_id": "wl-abc",
            "name": "lab",
            "project_id": "proj-1",
            "image": "python:3.12-alpine",
            "cpu_cores": 2,
            "ram_gb": 4,
            "gpu_ids": ["gpu-emu-0"],
            "gpu_fraction": 0.5,
            "vram_gb": 12,
            "container_port": 8888,
            "volume_name": "sarrera_ws_proj1_lab",
        }, emulated_gpus=True)
        hc = cfg_emu["HostConfig"]
        self.assertIn("no-new-privileges:true", hc["SecurityOpt"])
        self.assertIn("ALL", hc["CapDrop"])
        self.assertEqual(hc["PidsLimit"], 512)
        self.assertEqual(hc["NetworkMode"], "sarrera-user-workloads")
        self.assertNotIn("DeviceRequests", hc)
        self.assertIn("SARRERA_GPU_EMULATED=true", cfg_emu["Env"])
        self.assertEqual(cfg_emu["Labels"]["sarrera.managed"], "true")

        cfg_real = build_hardened_container_config({
            "workload_id": "wl-real",
            "image": "pytorch/pytorch:latest",
            "gpu_ids": ["gpu-0"],
            "gpu_fraction": 1.0,
            "vram_gb": 24,
        }, emulated_gpus=False)
        self.assertEqual(cfg_real["HostConfig"]["DeviceRequests"][0]["DeviceIDs"], ["0"])

    def test_http_lifecycle_and_auth(self) -> None:
        mock = InMemoryMockDocker()
        app = WorkerAgentApp(
            docker_client=mock,
            token="secret-token-xyz",
            emulated_spec="1xRTX4090:24GB:mps",
            node_name="test-node",
        )
        server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(app))
        port = server.server_address[1]
        t = threading.Thread(target=server.serve_forever, daemon=True)
        t.start()
        try:
            # Unauthorized telemetry must return 401
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/telemetry", timeout=3)
            self.assertEqual(ctx.exception.code, 401)

            def call(method: str, path: str, body=None):
                data = json.dumps(body).encode("utf-8") if body is not None else None
                req = urllib.request.Request(
                    f"http://127.0.0.1:{port}{path}",
                    data=data,
                    method=method,
                    headers={
                        "Authorization": "Bearer secret-token-xyz",
                        "Content-Type": "application/json",
                    },
                )
                with urllib.request.urlopen(req, timeout=5) as resp:
                    return resp.status, json.loads(resp.read().decode("utf-8"))

            status, res = call("POST", "/containers/launch", {
                "workload_id": "wl-test1",
                "name": "my-lab",
                "project_id": "proj-ai-research",
                "image": "python:3.12-alpine",
                "container_port": 8888,
                "gpu_ids": ["gpu-emu-0"],
                "gpu_fraction": 0.5,
                "vram_gb": 12.0,
                "volume_name": "sarrera_ws_proj_wltest1",
            })
            self.assertEqual(status, 201)
            cid = res["container_id"]
            self.assertTrue(res["host_port"] >= 32768)

            _, tel = call("GET", "/telemetry")
            self.assertTrue(tel["emulated_gpu_mode"])
            self.assertEqual(tel["gpus"][0]["vram_used_mb"], 12288)
            self.assertEqual(tel["gpus"][0]["vram_free_mb"], 12288)

            _, logs = call("GET", f"/containers/{cid}/logs?tail=50")
            self.assertIn("started", logs["logs"])

            # Stop (pause) keeps volume and frees VRAM
            call("POST", f"/containers/{cid}/stop", {"timeout_sec": 5, "remove": False})
            _, tel2 = call("GET", "/telemetry")
            self.assertEqual(tel2["gpus"][0]["vram_used_mb"], 0)
            self.assertIn("sarrera_ws_proj_wltest1", mock.volumes)

            # Remove with remove_volume=True clears both
            call("POST", f"/containers/{cid}/remove", {"force": True, "remove_volume": True, "volume_name": "sarrera_ws_proj_wltest1"})
            self.assertNotIn("sarrera_ws_proj_wltest1", mock.volumes)
        finally:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main()
