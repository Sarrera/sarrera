"""Unit & integration tests for Sarrera Agent Substrate (`services/agents`).

Run: python3 -m unittest discover -s services/agents -p "test_*.py" -v
"""

from __future__ import annotations

import io
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(__file__))
import app as agents_app  # noqa: E402
import document_intel as doc_intel  # noqa: E402
import sandbox_runner as sandbox  # noqa: E402
import substrate_engine as engine  # noqa: E402


class _MockHTTPResponse:
    def __init__(self, payload: dict, status: int = 200):
        self.status = status
        self._body = json.dumps(payload).encode("utf-8")

    def read(self) -> bytes:
        return self._body

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class AgentSubstrateTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".db")
        self._tmp.close()
        os.unlink(self._tmp.name)
        self._analytics_tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".db")
        self._analytics_tmp.close()
        os.unlink(self._analytics_tmp.name)
        engine.AGENTS_DB_PATH = self._tmp.name
        engine.ANALYTICS_DB_PATH = self._analytics_tmp.name
        engine.AUTH_HOST = ""
        engine.INFERENCE_BASE_URL = "http://discovery:8001/v1"
        engine.reset_init_cache()
        engine.ensure_initialized()

    def tearDown(self):
        for base_p in (self._tmp.name, self._analytics_tmp.name):
            for suffix in ("", "-wal", "-shm"):
                p = base_p + suffix
                if os.path.exists(p):
                    os.unlink(p)

    # 1. Default agent seeding + CRUD
    def test_default_agents_seeded_and_crud(self):
        agents = engine.list_agents()
        slugs = {a["slug"] for a in agents}
        self.assertTrue({"sarrera-analyst", "sarrera-coder", "sarrera-ops"}.issubset(slugs))

        created = engine.upsert_agent({
            "name": "Compliance Auditor",
            "slug": "compliance-auditor",
            "model": "sarrera-auto",
            "allowed_tools": ["calculator", "document_outline"],
            "approval_threshold": "moderate",
            "max_steps": 5,
        })
        self.assertEqual(created["slug"], "compliance-auditor")
        self.assertEqual(created["approval_threshold"], "moderate")
        self.assertTrue(engine.delete_agent(created["id"]))
        self.assertIsNone(engine.get_agent("compliance-auditor"))

    # 2. Safe tool execution: AST calculator & outline-first docs
    def test_safe_calculator_and_outline_navigation(self):
        self.assertEqual(engine.safe_eval_math("(1200 * 0.21) + 48"), 300)
        with self.assertRaises(ValueError):
            engine.safe_eval_math("__import__('os').system('id')")

        doc = engine.add_document(
            title="NIS2 Guide",
            content="# Intro\nLine A\n## Controls\nLine B\nLine C\n",
            owner="alice",
        )
        outline = engine.get_document_outline(doc["id"])
        self.assertEqual(len(outline["sections"]), 2)
        sec1 = engine.read_document_section(doc["id"], 1)
        self.assertIn("Controls", sec1["section_title"])
        self.assertIn("Line B", sec1["text"])

    # 3. Zero-bypass inference call through INFERENCE_BASE_URL with caller Bearer token
    def test_zero_bypass_inference_and_openai_tool_calls(self):
        captured_requests = []
        responses = [
            {
                "choices": [{
                    "message": {
                        "role": "assistant",
                        "content": "",
                        "tool_calls": [{
                            "id": "call_1",
                            "type": "function",
                            "function": {"name": "calculator", "arguments": json.dumps({"expression": "40 + 2"})},
                        }],
                    }
                }],
                "usage": {"total_tokens": 50},
            },
            {
                "choices": [{"message": {"role": "assistant", "content": "The answer is 42."}}],
                "usage": {"total_tokens": 30},
            },
        ]

        def fake_urlopen(req, timeout=60.0):
            captured_requests.append((req.full_url, req.get_header("Authorization"), json.loads(req.data.decode("utf-8"))))
            return _MockHTTPResponse(responses.pop(0))

        with patch("urllib.request.urlopen", side_effect=fake_urlopen):
            run = engine.start_run(
                agent_ref="sarrera-analyst",
                prompt="What is 40 + 2?",
                actor="dev@corp.local",
                user_groups=["admin"],
                dry_run=False,
                bearer_token="sk-user-virtual-key",
            )

        self.assertEqual(run["status"], "completed")
        self.assertEqual(run["output"], "The answer is 42.")
        self.assertEqual(run["total_tokens"], 80)
        self.assertEqual(len(captured_requests), 2)
        self.assertEqual(captured_requests[0][0], "http://discovery:8001/v1/chat/completions")
        self.assertEqual(captured_requests[0][1], "Bearer sk-user-virtual-key")
        self.assertEqual(run["journal"][0]["tool_name"], "calculator")
        self.assertEqual(run["journal"][0]["result"]["result"], 42)

    # 4. Deterministic Effect Journal idempotency
    def test_effect_journal_at_most_once_replay(self):
        call_counter = {"count": 0}

        def fake_impl(tool_name, args, actor, run_id):
            call_counter["count"] += 1
            return {"ok": True, "computed": 99}

        with patch.object(engine, "_run_tool_impl", side_effect=fake_impl):
            eff1, res1, replayed1 = engine.execute_tool_with_journal("run_x", 0, "calculator", {"expression": "99"}, actor="bob")
            eff2, res2, replayed2 = engine.execute_tool_with_journal("run_x", 0, "calculator", {"expression": "99"}, actor="bob")

        self.assertEqual(eff1, eff2)
        self.assertFalse(replayed1)
        self.assertTrue(replayed2)
        self.assertEqual(res1, res2)
        self.assertEqual(call_counter["count"], 1)

    # 5. Human-in-the-Loop DurableApproval (approve + reject)
    def test_durable_approval_approve_and_reject(self):
        paused = engine.start_run(
            agent_ref="sarrera-ops",
            prompt="Necesito desplegar reload en sarrera-node-2",
            actor="ops@corp.local",
            user_groups=["admin"],
            dry_run=True,
        )
        self.assertEqual(paused["status"], "waiting_approval")
        self.assertEqual(len(paused["approvals"]), 1)
        apr_id = paused["approvals"][0]["id"]

        resumed = engine.decide_approval(apr_id, "approved", decided_by="secops@corp.local", note="OK")
        self.assertEqual(resumed["approval"]["status"], "approved")
        self.assertEqual(resumed["run"]["status"], "completed")
        self.assertEqual(resumed["run"]["journal"][0]["tool_name"], "change_ticket_exec")

        paused2 = engine.start_run(
            agent_ref="sarrera-ops",
            prompt="Borrar nodo de producción",
            actor="ops@corp.local",
            user_groups=["admin"],
            dry_run=True,
        )
        apr_id2 = paused2["approvals"][0]["id"]
        rejected = engine.decide_approval(apr_id2, "rejected", decided_by="secops@corp.local", note="No change window")
        self.assertEqual(rejected["approval"]["status"], "rejected")
        self.assertEqual(rejected["run"]["status"], "completed")
        self.assertEqual(len(rejected["run"]["journal"]), 0)

    # 6. Execution budget enforcement
    def test_budget_enforcement_max_steps(self):
        agent = engine.upsert_agent({
            "name": "Tiny Budget",
            "slug": "tiny-budget",
            "allowed_tools": ["calculator"],
            "max_steps": 1,
            "max_tool_calls": 5,
            "approval_threshold": "never",
        })
        run = engine.start_run(
            agent_ref=agent["slug"],
            prompt="Calcula 10 + 5",
            actor="alice",
            user_groups=["admin"],
            dry_run=True,
        )
        self.assertEqual(run["status"], "budget_exceeded")
        self.assertIn("budget", run["error"].lower())

    # 7. Collaborative Versioned Artifacts optimistic concurrency
    def test_versioned_artifacts_optimistic_concurrency(self):
        v1 = engine.write_artifact(None, "Architecture Draft", "v1 body", author_id="alice", author_type="human")
        self.assertEqual(v1["current_version"], 1)

        v2 = engine.write_artifact(v1["id"], None, "v2 agent body", author_id="sarrera-coder", author_type="agent", expected_version=1)
        self.assertEqual(v2["current_version"], 2)
        self.assertEqual(len(v2["versions"]), 2)
        self.assertEqual(v2["versions"][0]["author_type"], "agent")
        self.assertEqual(v2["versions"][1]["author_type"], "human")

        with self.assertRaises(engine.ArtifactConflictError) as ctx:
            engine.write_artifact(v1["id"], None, "stale overwrite", author_id="alice", author_type="human", expected_version=1)
        self.assertEqual(ctx.exception.status, 409)
        self.assertEqual(ctx.exception.payload["latest_version"], 2)

    # 8. Long-term memory & GDPR Art. 17 erasure + SIEM event check
    def test_memory_save_search_and_gdpr_erasure_with_siem(self):
        engine.AUTH_HOST = "http://auth:8002"
        siem_events = []

        def fake_siem_post(req, timeout=2.5):
            siem_events.append((req.full_url, json.loads(req.data.decode("utf-8"))))
            return _MockHTTPResponse({"status": "recorded"})

        engine.save_memory("maria@corp.es", "Prefers concise Markdown tables", category="style")
        engine.save_memory("maria@corp.es", "Works in Barcelona", category="profile")
        self.assertEqual(len(engine.list_memories(subject="maria@corp.es", query="tables")), 1)

        with patch("urllib.request.urlopen", side_effect=fake_siem_post):
            erased = engine.erase_memories_for_subject("maria@corp.es", actor="dpo@corp.es")
        self.assertEqual(erased, 2)
        self.assertEqual(len(engine.list_memories(subject="maria@corp.es")), 0)
        self.assertTrue(any(e[1]["event_type"] == "AGENT_MEMORY_ERASED" for e in siem_events))

    # 9. MCP Connector SSRF validation
    def test_connector_ssrf_validation(self):
        for bad_url in (
            "http://169.254.169.254/latest/meta-data",
            "http://127.0.0.1:8080/mcp",
            "http://localhost:3000/rpc",
            "http://[::1]:8000/",
            "file:///etc/passwd",
        ):
            with self.assertRaises(engine.SubstrateError):
                engine.validate_connector_url(bad_url)

        conn = engine.upsert_connector({
            "name": "Corp Jira MCP",
            "kind": "mcp_http",
            "base_url": "https://mcp.corp.example/rpc",
            "risk": "moderate",
        })
        self.assertEqual(conn["base_url"], "https://mcp.corp.example/rpc")
        self.assertTrue(engine.delete_connector(conn["id"]))

    # 10. Scheduler + OpenAI HTTP endpoints
    def test_scheduler_and_http_openai_endpoints(self):
        sched = engine.upsert_schedule({
            "name": "Nightly Math",
            "agent_id": "sarrera-analyst",
            "prompt": "Calcula 7 * 6",
            "interval_minutes": 15,
        })
        triggered_run = engine.trigger_schedule(sched["id"], actor="cron", dry_run=True)
        self.assertEqual(triggered_run["status"], "completed")
        self.assertIn("42", triggered_run["output"])

        srv = ThreadingHTTPServer(("127.0.0.1", 0), agents_app.AgentsHandler)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{srv.server_port}"
        try:
            with urllib.request.urlopen(f"{base}/health", timeout=5) as r:
                health = json.loads(r.read().decode("utf-8"))
                self.assertEqual(health["status"], "ok")
                self.assertEqual(health["version"], engine.VERSION)

            with urllib.request.urlopen(f"{base}/v1/models", timeout=5) as r:
                models = json.loads(r.read().decode("utf-8"))
                self.assertTrue(any(m["id"] == "agent/sarrera-analyst" for m in models["data"]))

            req = urllib.request.Request(
                f"{base}/v1/chat/completions",
                data=json.dumps({
                    "model": "agent/sarrera-analyst",
                    "messages": [{"role": "user", "content": "Calcula 12 + 8"}],
                    "dry_run": True,
                }).encode("utf-8"),
                method="POST",
                headers={"Content-Type": "application/json", "X-User-Email": "dev@corp.es"},
            )
            with urllib.request.urlopen(req, timeout=5) as r:
                comp = json.loads(r.read().decode("utf-8"))
                self.assertEqual(comp["object"], "chat.completion")
                self.assertIn("20", comp["choices"][0]["message"]["content"])
                self.assertEqual(comp["sarrera_substrate"]["status"], "completed")

            # Streaming SSE OpenAI mode
            s_req = urllib.request.Request(
                f"{base}/v1/chat/completions",
                data=json.dumps({
                    "model": "agent/sarrera-analyst",
                    "messages": [{"role": "user", "content": "Calcula 5 * 9"}],
                    "stream": True,
                    "dry_run": True,
                }).encode("utf-8"),
                method="POST",
                headers={"Content-Type": "application/json", "X-User-Email": "dev@corp.es"},
            )
            with urllib.request.urlopen(s_req, timeout=5) as r:
                self.assertIn("text/event-stream", r.headers.get("Content-Type", ""))
                sse_body = r.read().decode("utf-8")
                self.assertIn("chat.completion.chunk", sse_body)
                self.assertIn("45", sse_body)
                self.assertIn("data: [DONE]", sse_body)
        finally:
            srv.shutdown()
            srv.server_close()

    # 11. Binary Document Extraction (DOCX/XLSX/PPTX/HTML/CSV/scanned PDF) + Hybrid RRF Search
    def test_binary_document_extraction_and_hybrid_search(self):
        # DOCX
        docx_buf = io.BytesIO()
        with zipfile.ZipFile(docx_buf, "w") as zf:
            zf.writestr(
                "word/document.xml",
                '<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
                '<w:body><w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Architecture</w:t></w:r></w:p>'
                '<w:p><w:r><w:t>Zero bypass gateway using Caddy.</w:t></w:r></w:p></w:body></w:document>',
            )
        docx_doc = engine.upload_binary_document("arch.docx", docx_buf.getvalue(), owner="alice")
        self.assertEqual(docx_doc["format"], "docx")
        self.assertFalse(docx_doc["needs_ocr"])

        # XLSX
        xlsx_buf = io.BytesIO()
        with zipfile.ZipFile(xlsx_buf, "w") as zf:
            zf.writestr("xl/sharedStrings.xml", '<sst><si><t>Node</t></si><si><t>GPU</t></si></sst>')
            zf.writestr(
                "xl/worksheets/sheet1.xml",
                '<worksheet><sheetData><row><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>'
                '<row><c r="A2"><v>47</v></c><c r="B2"><v>4090</v></c></row></sheetData></worksheet>',
            )
        xlsx_ext = doc_intel.extract_document("nodes.xlsx", xlsx_buf.getvalue())
        self.assertIn("## Sheet 1", xlsx_ext["markdown"])
        self.assertIn("4090", xlsx_ext["markdown"])

        # PPTX
        pptx_buf = io.BytesIO()
        with zipfile.ZipFile(pptx_buf, "w") as zf:
            zf.writestr("ppt/slides/slide1.xml", '<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Keynote Sarrera</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>')
        pptx_ext = doc_intel.extract_document("deck.pptx", pptx_buf.getvalue())
        self.assertIn("Keynote Sarrera", pptx_ext["markdown"])

        # HTML & CSV & Scanned PDF
        html_ext = doc_intel.extract_document("page.html", b"<h1>Policy</h1><script>evil()</script><p>NIS2 rules</p>")
        self.assertIn("# Policy", html_ext["markdown"])
        self.assertNotIn("evil()", html_ext["markdown"])

        csv_ext = doc_intel.extract_document("metrics.csv", b"col1,col2\na,10\n")
        self.assertIn("| col1 | col2 |", csv_ext["markdown"])

        pdf_ext = doc_intel.extract_document("scan.pdf", b"%PDF-1.4\n%binary-only-image-no-text\n%%EOF")
        self.assertTrue(pdf_ext["needs_ocr"])

        # Hybrid RRF Search
        hits = engine.search_documents_hybrid("Zero bypass Caddy")
        self.assertGreaterEqual(len(hits), 1)
        self.assertEqual(hits[0]["document_id"], docx_doc["id"])

    # 12. Isolated Python Sandbox (AST + python -I subprocess)
    def test_python_sandbox_isolation(self):
        res = sandbox.run_python_sandbox("import statistics\nprint(round(statistics.mean([10.0, 20.0, 30.0]), 1))")
        self.assertTrue(res["ok"])
        self.assertIn("20.0", res["stdout"])

        for bad_code in (
            "import os\nprint(os.listdir('.'))",
            "open('/etc/passwd').read()",
            "().__class__.__bases__[0].__subclasses__()",
            "eval('1+1')",
        ):
            with self.assertRaises(sandbox.SandboxSecurityError):
                sandbox.run_python_sandbox(bad_code)

    # 13. Governed Read-Only SQL Analytics & Thread Branching (fork_run)
    def test_readonly_sql_and_thread_forking(self):
        ds = engine.import_dataset("Q4 Latency", "service,ms\nauth,12\ndiscovery,18\n")
        self.assertEqual(ds["row_count"], 2)

        q = engine.execute_readonly_sql(f'SELECT service, ms FROM "{ds["table_name"]}" ORDER BY ms DESC')
        self.assertEqual(q["row_count"], 2)
        self.assertEqual(q["rows"][0][0], "discovery")

        for bad_sql in (
            "DROP TABLE ds_sarrera_sla_metrics",
            "ATTACH DATABASE '/tmp/x.db' AS x",
            "PRAGMA table_info(ds_sarrera_sla_metrics)",
            "SELECT 1; DELETE FROM ds_sarrera_sla_metrics",
        ):
            with self.assertRaises(engine.SubstrateError):
                engine.execute_readonly_sql(bad_sql)

        parent = engine.start_run("sarrera-analyst", "Consulta SQL del dataset SLA", actor="alice", user_groups=["admin"], dry_run=True)
        self.assertEqual(parent["status"], "completed")
        self.assertEqual(parent["journal"][0]["tool_name"], "sql_query_readonly")

        forked = engine.fork_run(parent["id"], "Calcula 25 * 4", actor="alice", user_groups=["admin"], dry_run=True)
        self.assertEqual(forked["parent_thread_id"], parent["thread_id"])
        self.assertEqual(forked["status"], "completed")
        self.assertIn("100", forked["output"])


if __name__ == "__main__":
    unittest.main()
