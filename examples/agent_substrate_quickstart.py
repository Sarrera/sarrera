#!/usr/bin/env python3
"""Runnable quickstart & end-to-end walkthrough for Sarrera Agent Substrate (v1.12.0+).

Modes:
  1. Local throwaway server (no Docker/GPU required):
     python3 examples/agent_substrate_quickstart.py --local

  2. Live Sarrera cluster (via Caddy /admin/agents or agents.<domain>):
     python3 examples/agent_substrate_quickstart.py \
       --base-url https://sarrera.local/admin/agents \
       --cookie "sarrera_session=..." --insecure
"""

from __future__ import annotations

import argparse
import json
import os
import ssl
import sys
import tempfile
import threading
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from typing import Any, Dict, Optional, Tuple


class Client:
    def __init__(self, base_url: str, cookie: str = "", api_key: str = "", insecure: bool = False):
        self.base_url = base_url.rstrip("/")
        self.cookie = cookie
        self.api_key = api_key
        self.ssl_ctx = ssl._create_unverified_context() if insecure else None

    def req(self, method: str, path: str, body: Optional[Dict[str, Any]] = None) -> Tuple[int, Dict[str, Any]]:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        if self.cookie:
            headers["Cookie"] = self.cookie
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"

        req = urllib.request.Request(f"{self.base_url}{path}", data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=15, context=self.ssl_ctx) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8", errors="replace")
            try:
                return exc.code, json.loads(raw)
            except Exception:
                return exc.code, {"raw": raw}


def run_walkthrough(client: Client) -> None:
    print("1. Checking Agent Substrate /health...")
    status, health = client.req("GET", "/health")
    assert status == 200 and health.get("status") == "ok", f"Unexpected health: {status} {health}"
    print(f"   OK -> service={health['service']} version={health['version']} agents={health['stats']['agents_total']}")

    print("2. Invoking OpenAI-compatible /v1/models & /v1/chat/completions (dry_run)...")
    status, models = client.req("GET", "/v1/models")
    assert status == 200 and any(m["id"] == "agent/sarrera-analyst" for m in models["data"])
    status, comp = client.req(
        "POST",
        "/v1/chat/completions",
        {
            "model": "agent/sarrera-analyst",
            "messages": [{"role": "user", "content": "Calcula 1250 * 21 + 450"}],
            "dry_run": True,
        },
    )
    assert status == 200 and "26700" in comp["choices"][0]["message"]["content"], f"Unexpected completion: {comp}"
    print(f"   OK -> model={comp['model']} status={comp['sarrera_substrate']['status']} answer={comp['choices'][0]['message']['content']}")

    print("3. Indexing an outline-first document...")
    status, doc_res = client.req(
        "POST",
        "/documents",
        {
            "title": "Demo DRP Runbook",
            "content": "# Overview\nRPO 15m.\n## Failover\n1. Promote replica.\n2. Verify Caddy.\n",
        },
    )
    assert status == 200, f"Document failed: {doc_res}"
    doc_id = doc_res["document"]["id"]
    status, outline = client.req("GET", f"/documents/{doc_id}/outline")
    assert status == 200 and len(outline["sections"]) == 2
    print(f"   OK -> doc={doc_id} sections={[s['title'] for s in outline['sections']]}")

    print("4. Testing Collaborative Versioned Artifacts & HTTP 409 Conflict...")
    status, v1 = client.req(
        "POST",
        "/artifacts",
        {"title": "Quickstart Spec", "content": "# v1\nInitial human draft\n", "author_type": "human"},
    )
    assert status == 200 and v1["artifact"]["current_version"] == 1
    art_id = v1["artifact"]["id"]

    status, v2 = client.req(
        "POST",
        "/artifacts",
        {
            "id": art_id,
            "content": "# v2\nUpdated by agent\n",
            "author_type": "agent",
            "expected_version": 1,
        },
    )
    assert status == 200 and v2["artifact"]["current_version"] == 2

    status, conflict = client.req(
        "POST",
        "/artifacts",
        {"id": art_id, "content": "stale overwrite", "author_type": "human", "expected_version": 1},
    )
    assert status == 409 and conflict["latest_version"] == 2, f"Expected 409 conflict: {status} {conflict}"
    print(f"   OK -> artifact={art_id} v1->v2 succeeded, stale v1 blocked with HTTP 409 (latest_version=2)")

    print("5. Triggering Human-in-the-Loop (HITL) Destructive Gate & Effect Journal...")
    status, paused = client.req(
        "POST",
        "/runs",
        {
            "agent_slug": "sarrera-ops",
            "prompt": "Desplegar reload de workers en sarrera-node-2",
            "dry_run": True,
        },
    )
    assert status == 200 and paused["run"]["status"] == "waiting_approval", f"Expected pause: {paused}"
    apr_id = paused["run"]["approvals"][0]["id"]
    print(f"   Paused run={paused['run']['id']} waiting approval={apr_id}")

    status, resumed = client.req(
        "POST",
        f"/approvals/{apr_id}/decide",
        {"decision": "approved", "note": "Verified by quickstart script"},
    )
    assert status == 200 and resumed["run"]["status"] == "completed"
    eff_id = resumed["run"]["journal"][0]["effect_id"]
    print(f"   OK -> Approved & resumed! effect_id={eff_id} final_status={resumed['run']['status']}")

    print("6. Verifying SSRF protection on MCP connectors...")
    status, ssrf_err = client.req(
        "POST",
        "/connectors",
        {"name": "SSRF Probe", "base_url": "http://169.254.169.254/latest/meta-data"},
    )
    assert status == 400, f"Expected SSRF rejection 400, got {status}: {ssrf_err}"
    print(f"   OK -> Cloud metadata SSRF blocked (HTTP 400: {ssrf_err['error']})")

    print("7. Storing memory & executing GDPR Art. 17 erasure...")
    status, _ = client.req(
        "POST",
        "/memories",
        {"subject": "quickstart@corp.es", "category": "preference", "fact": "Uses bilingual ES/EN summaries"},
    )
    assert status == 200
    status, erased = client.req("POST", "/memories/erase", {"subject": "quickstart@corp.es"})
    assert status == 200 and erased["erased_count"] >= 1
    print(f"   OK -> Erased {erased['erased_count']} memory fact(s) for quickstart@corp.es")

    print("8. Testing Hybrid RRF Search, Python Sandbox (-I) & Governed Read-Only SQL...")
    status, hits = client.req("POST", "/documents/search", {"query": "Promote replica Caddy"})
    assert status == 200 and len(hits.get("results") or []) >= 1
    print(f"   OK -> Hybrid RRF hits={len(hits['results'])} top_score={hits['results'][0]['score']}")

    status, sbx = client.req("POST", "/sandbox/eval", {"code": "import statistics\nprint(statistics.mean([10.0, 20.0, 30.0]))"})
    assert status == 200 and sbx["ok"] is True and "20.0" in sbx["stdout"]
    print(f"   OK -> Sandbox stdout={sbx['stdout'].strip()} ({sbx['duration_ms']}ms)")

    status, sql_res = client.req(
        "POST",
        "/datasets/query",
        {"sql": "SELECT node, tier, requests FROM ds_sarrera_sla_metrics ORDER BY requests DESC"},
    )
    assert status == 200 and sql_res["row_count"] >= 1
    print(f"   OK -> SQL rows={sql_res['row_count']} top_node={sql_res['rows'][0][0]}")

    status, forked = client.req(
        "POST",
        f"/runs/{resumed['run']['id']}/fork",
        {"prompt": "Calcula 10 + 15", "dry_run": True},
    )
    assert status == 200 and forked["run"]["parent_thread_id"] == resumed["run"]["thread_id"]
    print(f"   OK -> Forked run={forked['run']['id']} parent_thread={forked['run']['parent_thread_id']}")

    print("9. Delegating via Supervisor Subagent (`sarrera-supervisor`) & inspecting Event Log...")
    status, sup_res = client.req(
        "POST",
        "/runs",
        {
            "agent_slug": "sarrera-supervisor",
            "prompt": "Orquestar y delegar análisis SQL de SLA al analista",
            "dry_run": True,
        },
    )
    assert status == 200 and sup_res["run"]["status"] == "completed"
    child_id = sup_res["run"]["journal"][0]["result"]["child_run_id"]
    status, ev_res = client.req("GET", f"/runs/{sup_res['run']['id']}/events")
    assert status == 200 and len(ev_res.get("events") or []) >= 3
    print(f"   OK -> Supervisor run={sup_res['run']['id']} delegated child={child_id} events={len(ev_res['events'])}")

    print("\nAll 9 Agent Substrate workflows passed!")


def main() -> int:
    parser = argparse.ArgumentParser(description="Sarrera Agent Substrate Quickstart Walkthrough")
    parser.add_argument("--local", action="store_true", help="Run against an ephemeral in-process AgentsHandler (default if --base-url omitted)")
    parser.add_argument("--base-url", default="", help="Live Sarrera agents base URL, e.g. https://sarrera.local/admin/agents")
    parser.add_argument("--cookie", default="", help="Cookie header, e.g. 'sarrera_session=...'")
    parser.add_argument("--api-key", default="", help="Optional Bearer Virtual API Key")
    parser.add_argument("--insecure", action="store_true", help="Skip TLS certificate verification for self-signed dev certs")
    args = parser.parse_args()

    if args.base_url and not args.local:
        run_walkthrough(Client(args.base_url, cookie=args.cookie, api_key=args.api_key, insecure=args.insecure))
        return 0

    repo_root = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
    sys.path.insert(0, os.path.join(repo_root, "services", "agents"))
    import app as agents_app  # type: ignore
    import substrate_engine as engine  # type: ignore

    tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".db")
    tmp.close()
    os.unlink(tmp.name)
    atmp = tempfile.NamedTemporaryFile(delete=False, suffix=".db")
    atmp.close()
    os.unlink(atmp.name)

    engine.AGENTS_DB_PATH = tmp.name
    engine.ANALYTICS_DB_PATH = atmp.name
    engine.AUTH_HOST = ""
    engine.reset_init_cache()
    engine.ensure_initialized()

    srv = ThreadingHTTPServer(("127.0.0.1", 0), agents_app.AgentsHandler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        print(f"[local] Ephemeral ai-agents server listening on http://127.0.0.1:{srv.server_port}\n")
        run_walkthrough(Client(f"http://127.0.0.1:{srv.server_port}"))
    finally:
        srv.shutdown()
        srv.server_close()
        for base_p in (tmp.name, atmp.name):
            for suffix in ("", "-wal", "-shm"):
                p = base_p + suffix
                if os.path.exists(p):
                    os.unlink(p)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
