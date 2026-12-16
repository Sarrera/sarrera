import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(__file__))
import router_engine as re_mod


MOCK_LITELLM_MODELS = [
    {
        "model_name": "premium-coder",
        "litellm_params": {"model": "ollama/qwen2.5-coder:32b", "rpm": 180},
    },
    {
        "model_name": "premium-reasoning",
        "litellm_params": {"model": "ollama/deepseek-r1:14b", "rpm": 180},
    },
    {
        "model_name": "basic-coder",
        "litellm_params": {"model": "ollama/qwen2.5-coder:7b", "rpm": 60},
    },
]

MOCK_HOSTS = [
    {
        "host": "192.168.252.47",
        "node_name": "sarrera-node-2",
        "reachable": True,
        "models": ["qwen2.5-coder:32b", "deepseek-r1:14b", "qwen2.5-coder:7b"],
        "running_models": [{"name": "qwen2.5-coder:7b", "model": "qwen2.5-coder:7b"}],
        "litellm_routes": [
            {"model_name": "premium-coder"},
            {"model_name": "premium-reasoning"},
            {"model_name": "basic-coder"},
        ],
    },
    {
        "host": "192.168.252.50",
        "node_name": "sarrera-node-3",
        "reachable": True,
        "models": ["qwen2.5-coder:7b"],
        "running_models": [],
        "litellm_routes": [{"model_name": "basic-coder"}],
    },
]


class SmartRouterEngineTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".json")
        self._tmp.close()
        os.unlink(self._tmp.name)
        re_mod.ROUTER_CONFIG_FILE = self._tmp.name
        re_mod.clear_router_history(reset_counters=True)

    def tearDown(self):
        if os.path.exists(self._tmp.name):
            os.unlink(self._tmp.name)

    # ------------------------------------------------------------------
    # 1. Routing Modes: auto_only, override, load_balance_only, disabled
    # ------------------------------------------------------------------
    def test_auto_only_mode_passthrough_vs_sarrera_auto(self):
        re_mod.save_router_config({"enabled": True, "routing_mode": "auto_only"})
        # Explicit model must pass through unchanged
        res_explicit = re_mod.route_inference_request(
            body={"model": "basic-coder", "messages": [{"role": "user", "content": "Refactoriza este microservicio en Python con asyncio"}]},
            requested_model="basic-coder",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res_explicit["decision"], "passthrough")
        self.assertFalse(res_explicit["routed"])
        self.assertEqual(res_explicit["selected_model"], "basic-coder")

        # Virtual model sarrera-auto must route intelligently
        res_auto = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Refactoriza este microservicio en Python con asyncio y concurrency"}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res_auto["decision"], "routed")
        self.assertTrue(res_auto["routed"])
        self.assertEqual(res_auto["category"], "coding_complex")
        self.assertEqual(res_auto["selected_model"], "premium-coder")

    def test_override_mode_and_bypass_models(self):
        re_mod.save_router_config({
            "enabled": True,
            "routing_mode": "override",
            "bypass_models": ["premium-reasoning"],
        })
        # Non-bypassed explicit model gets overridden
        res = re_mod.route_inference_request(
            body={"model": "basic-coder", "messages": [{"role": "user", "content": "Analiza paso a paso la ecuación diferencial y demuestra el teorema"}]},
            requested_model="basic-coder",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res["decision"], "routed")
        self.assertEqual(res["category"], "reasoning_math")
        self.assertEqual(res["selected_model"], "premium-reasoning")

        # Bypassed model passes through untouched
        res_bypass = re_mod.route_inference_request(
            body={"model": "premium-reasoning", "messages": [{"role": "user", "content": "Hola"}]},
            requested_model="premium-reasoning",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res_bypass["decision"], "passthrough")
        self.assertEqual(res_bypass["selected_model"], "premium-reasoning")

    def test_disabled_mode_resolves_virtual_model_to_fallback(self):
        re_mod.save_router_config({"enabled": False, "default_fallback_model": "basic-coder"})
        res = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Hola"}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res["decision"], "passthrough")
        self.assertEqual(res["mode"], "disabled")
        self.assertEqual(res["selected_model"], "basic-coder")

    # ------------------------------------------------------------------
    # 2. Heuristic Classifier across all 7 Categories
    # ------------------------------------------------------------------
    def test_heuristic_classifier_all_categories(self):
        # 1) vision_multimodal
        c_vis = re_mod.classify_heuristic({
            "messages": [{"role": "user", "content": [{"type": "text", "text": "Describe"}, {"type": "image_url", "image_url": {"url": "data:image/png;base64,AAA"}}]}]
        })
        self.assertEqual(c_vis["category"], "vision_multimodal")

        # 2) tool_calling
        c_tool = re_mod.classify_heuristic({
            "messages": [{"role": "user", "content": "Consulta el saldo"}],
            "tools": [{"type": "function", "function": {"name": "get_balance"}}],
        })
        self.assertEqual(c_tool["category"], "tool_calling")

        # 3) coding_complex
        c_cc = re_mod.classify_heuristic({
            "messages": [{"role": "user", "content": "```python\nasync def worker():\n    pass\n```\nRefactoriza este código para evitar race condition y deadlock en kubernetes."}]
        })
        self.assertEqual(c_cc["category"], "coding_complex")

        # 4) reasoning_math
        c_rm = re_mod.classify_heuristic({
            "messages": [{"role": "user", "content": "Demuestra paso a paso la probabilidad y compara pros y contras de esta estrategia."}]
        })
        self.assertEqual(c_rm["category"], "reasoning_math")

        # 5) coding_simple
        c_cs = re_mod.classify_heuristic({
            "messages": [{"role": "user", "content": "Dame un comando curl y jq para formatear este json"}]
        })
        self.assertEqual(c_cs["category"], "coding_simple")

        # 6) long_context
        c_lc = re_mod.classify_heuristic(
            {"messages": [{"role": "user", "content": "Resumen del documento corporativo: " + ("texto informativo " * 800)}]},
            long_context_threshold=500,
        )
        self.assertEqual(c_lc["category"], "long_context")

        # 7) general_chat
        c_gc = re_mod.classify_heuristic({
            "messages": [{"role": "user", "content": "Hola, ¿puedes redactar un saludo amable para un cliente?"}]
        })
        self.assertEqual(c_gc["category"], "general_chat")

    # ------------------------------------------------------------------
    # 3. Hybrid Mini-LLM Classifier + Fallback
    # ------------------------------------------------------------------
    def test_hybrid_mini_llm_overrides_ambiguous_prompt(self):
        re_mod.save_router_config({
            "enabled": True,
            "routing_mode": "auto_only",
            "llm_classifier": {
                "enabled": True,
                "endpoint_mode": "litellm",
                "model": "basic-coder",
                "confidence_threshold": 0.72,
                "timeout_sec": 2.0,
            },
        })
        # Mid-length ambiguous prompt produces heuristic confidence 0.58 (< 0.72)
        ambiguous_text = "Tengo un problema extraño con el rendimiento del sistema de pagos y necesito entender qué está pasando antes de la reunión con dirección de mañana por la tarde."
        mock_http_resp = json.dumps({
            "choices": [{
                "message": {
                    "content": '{"category": "reasoning_math", "confidence": 0.91, "reason": "root-cause system analysis"}'
                }
            }]
        }).encode("utf-8")

        class _FakeResp:
            def read(self):
                return mock_http_resp
            def __enter__(self):
                return self
            def __exit__(self, *args):
                return False

        with patch("router_engine.urllib.request.urlopen", return_value=_FakeResp()):
            res = re_mod.route_inference_request(
                body={"model": "sarrera-auto", "messages": [{"role": "user", "content": ambiguous_text}]},
                requested_model="sarrera-auto",
                tier_id="tier-premium",
                litellm_models=MOCK_LITELLM_MODELS,
                inv_hosts=MOCK_HOSTS,
            )

        self.assertEqual(res["classifier"], "hybrid_llm")
        self.assertEqual(res["category"], "reasoning_math")
        self.assertEqual(res["selected_model"], "premium-reasoning")
        self.assertFalse(res["llm_fallback"])

    def test_hybrid_mini_llm_timeout_falls_back_gracefully(self):
        re_mod.save_router_config({
            "enabled": True,
            "routing_mode": "auto_only",
            "llm_classifier": {
                "enabled": True,
                "confidence_threshold": 0.72,
                "timeout_sec": 0.5,
            },
        })
        ambiguous_text = "Necesito revisar el enfoque del proyecto para el trimestre que viene y preparar todos los puntos clave para la reunión con los equipos de producto y dirección."
        with patch("router_engine.urllib.request.urlopen", side_effect=TimeoutError("timed out")):
            res = re_mod.route_inference_request(
                body={"model": "sarrera-auto", "messages": [{"role": "user", "content": ambiguous_text}]},
                requested_model="sarrera-auto",
                tier_id="tier-premium",
                litellm_models=MOCK_LITELLM_MODELS,
                inv_hosts=MOCK_HOSTS,
            )

        self.assertEqual(res["classifier"], "heuristic")
        self.assertTrue(res["llm_fallback"])
        snap = re_mod.get_router_status_snapshot()
        self.assertEqual(snap["counters"]["llm_classifier_fallbacks"], 1)

    # ------------------------------------------------------------------
    # 4. Optimization Strategies & Load Balance Only (Mode C)
    # ------------------------------------------------------------------
    def test_strategies_vram_warm_and_cost_speed(self):
        # basic-coder is warm in VRAM on sarrera-node-2 and has cost_tier=1
        re_mod.save_router_config({"enabled": True, "routing_mode": "auto_only", "strategy": "vram_warm"})
        res_warm = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Hola, dime un chiste corto"}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res_warm["selected_model"], "basic-coder")
        self.assertTrue(res_warm["is_vram_warm"])

        re_mod.save_router_config({"enabled": True, "routing_mode": "auto_only", "strategy": "cost_speed"})
        res_cost = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Hola, resume esto"}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res_cost["selected_model"], "basic-coder")

    def test_load_balance_only_skips_classification_and_picks_free_slots(self):
        re_mod.save_router_config({"enabled": True, "routing_mode": "load_balance_only", "lb_scope": "all"})
        # Saturate node-2 while node-3 (which only serves basic-coder) is completely free
        active_reqs = [
            {"target_host": "192.168.252.47"},
            {"target_host": "192.168.252.47"},
        ]
        res = re_mod.route_inference_request(
            body={"model": "premium-coder", "messages": [{"role": "user", "content": "Refactoriza esto con algoritmo complejo"}]},
            requested_model="premium-coder",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
            active_requests=active_reqs,
            qos_config={"default_node_max_slots": 2, "node_limits": {"192.168.252.47": 2, "192.168.252.50": 2}},
        )
        self.assertEqual(res["decision"], "load_balanced")
        self.assertEqual(res["classifier"], "load_balance_only")
        self.assertEqual(res["selected_model"], "basic-coder")
        self.assertEqual(res["best_node_name"], "sarrera-node-3")

    # ------------------------------------------------------------------
    # 5. RBAC, Tier Enforcement, Transparency Headers & SSE Banner
    # ------------------------------------------------------------------
    def test_tier_and_allowed_models_rbac_enforcement(self):
        re_mod.save_router_config({"enabled": True, "routing_mode": "auto_only", "strategy": "quality_first"})
        # tier-basic user asking complex code -> must NOT get premium-coder
        res_basic = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Refactoriza este microservicio kubernetes con asyncio"}]},
            requested_model="sarrera-auto",
            tier_id="tier-basic",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res_basic["selected_model"], "basic-coder")

        # tier-premium user restricted via allowed_models=['premium-reasoning']
        res_rbac = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Refactoriza este microservicio kubernetes con asyncio"}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            allowed_models=["premium-reasoning"],
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertEqual(res_rbac["selected_model"], "premium-reasoning")

    def test_sse_banner_ascii_headers_and_langfuse_metadata(self):
        re_mod.save_router_config({
            "enabled": True,
            "routing_mode": "auto_only",
            "notify_client_on_route": True,
            "include_details_in_banner": True,
            "inject_langfuse_metadata": True,
        })
        res = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Demuestra paso a paso la ecuación"}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
        )
        self.assertIn("[Sarrera Router]", res["notify_banner"])
        self.assertIn(res["selected_model"], res["notify_banner"])
        self.assertIsNotNone(res["langfuse_metadata"])
        self.assertEqual(res["langfuse_metadata"]["selected_model"], res["selected_model"])

        # All HTTP headers must be pure ASCII/latin-1 encodable
        for hk, hv in res["headers"].items():
            hk.encode("ascii")
            hv.encode("ascii")

    def test_discovery_merges_agent_models_and_delegates_agent_chat_after_dlp(self):
        import app as disc_app

        class FakeUpstream(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                if self.path == "/v1/models":
                    body = json.dumps({"object": "list", "data": [{"id": "basic-coder", "object": "model"}]}).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()

            def do_POST(self):
                length = int(self.headers.get("Content-Length") or "0")
                req_json = json.loads(self.rfile.read(length).decode("utf-8"))
                body = json.dumps({
                    "id": "chatcmpl-ag1",
                    "object": "chat.completion",
                    "model": req_json.get("model"),
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": "Agent OK"}, "finish_reason": "stop"}],
                }).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        class FakeAgents(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                if self.path == "/v1/models":
                    body = json.dumps({"object": "list", "data": [{"id": "agent/sarrera-analyst", "object": "model"}]}).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()

            def do_POST(self):
                length = int(self.headers.get("Content-Length") or "0")
                req_json = json.loads(self.rfile.read(length).decode("utf-8"))
                body = json.dumps({
                    "id": "chatcmpl-ag-delegated",
                    "object": "chat.completion",
                    "model": req_json.get("model"),
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": "Delegated to substrate"}, "finish_reason": "stop"}],
                }).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        up_srv = ThreadingHTTPServer(("127.0.0.1", 0), FakeUpstream)
        ag_srv = ThreadingHTTPServer(("127.0.0.1", 0), FakeAgents)
        disc_srv = ThreadingHTTPServer(("127.0.0.1", 0), disc_app.PrometheusDiscoveryHandler)
        for s in (up_srv, ag_srv, disc_srv):
            threading.Thread(target=s.serve_forever, daemon=True).start()

        old_litellm = disc_app.LITELLM_HOST
        old_agents = disc_app.AGENTS_HOST
        disc_app.LITELLM_HOST = f"http://127.0.0.1:{up_srv.server_port}"
        disc_app.AGENTS_HOST = f"http://127.0.0.1:{ag_srv.server_port}"
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{disc_srv.server_port}/v1/models", timeout=5) as r:
                models = json.loads(r.read().decode("utf-8"))
                ids = {m["id"] for m in models["data"]}
                self.assertIn("basic-coder", ids)
                self.assertIn("agent/sarrera-analyst", ids)

            req = urllib.request.Request(
                f"http://127.0.0.1:{disc_srv.server_port}/v1/chat/completions",
                data=json.dumps({
                    "model": "agent/sarrera-analyst",
                    "messages": [{"role": "user", "content": "Hello substrate"}],
                }).encode("utf-8"),
                method="POST",
                headers={"Content-Type": "application/json"},
            )
            with urllib.request.urlopen(req, timeout=5) as r:
                self.assertEqual(r.headers.get("X-Sarrera-Agent-Substrate"), "true")
                comp = json.loads(r.read().decode("utf-8"))
                self.assertEqual(comp["choices"][0]["message"]["content"], "Delegated to substrate")
        finally:
            disc_app.LITELLM_HOST = old_litellm
            disc_app.AGENTS_HOST = old_agents
            for s in (disc_srv, ag_srv, up_srv):
                s.shutdown()
                s.server_close()

    # ------------------------------------------------------------------
    # 5. KV-Cache Sticky Session Routing
    # ------------------------------------------------------------------
    def test_kv_cache_sticky_session_routing(self):
        re_mod.save_router_config({
            "enabled": True,
            "routing_mode": "auto_only",
            "strategy": "balanced",
            "kv_sticky_routing": True,
            "kv_sticky_ttl_sec": 300,
            "kv_sticky_boost": 0.45,
        })
        followup_prompt = "Dame un comando curl para diagnosticar el endpoint"
        # Baseline with a fresh session selects basic-coder (miss)
        r_baseline = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": followup_prompt}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
            session_id="thr_fresh_baseline",
        )
        self.assertEqual(r_baseline["selected_model"], "basic-coder")
        self.assertFalse(r_baseline["kv_sticky_hit"])
        self.assertEqual(r_baseline["headers"]["X-Sarrera-Router-KV-Sticky"], "miss")

        # Turn 1 on thr_demo_kv_1: coding_complex selects premium-coder and records affinity
        r1 = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": "Refactoriza este microservicio kubernetes asyncio"}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
            session_id="thr_demo_kv_1",
        )
        self.assertEqual(r1["selected_model"], "premium-coder")
        self.assertFalse(r1["kv_sticky_hit"])

        # Turn 2 on thr_demo_kv_1: follow-up sticks to premium-coder with KV-Sticky boost
        r2 = re_mod.route_inference_request(
            body={"model": "sarrera-auto", "messages": [{"role": "user", "content": followup_prompt}]},
            requested_model="sarrera-auto",
            tier_id="tier-premium",
            litellm_models=MOCK_LITELLM_MODELS,
            inv_hosts=MOCK_HOSTS,
            session_id="thr_demo_kv_1",
        )
        self.assertEqual(r2["selected_model"], "premium-coder")
        self.assertTrue(r2["kv_sticky_hit"])
        self.assertEqual(r2["headers"]["X-Sarrera-Router-KV-Sticky"], "hit")
        self.assertGreaterEqual(re_mod.ROUTER_COUNTERS["kv_sticky_hits"], 1)


if __name__ == "__main__":
    unittest.main()
