"""Sarrera Agent Substrate HTTP & SSE Service (`ai-agents`, port 8003).

Zero-dependency Python 3.12 stdlib HTTP server exposing:
- Durable agent runs, Effect Journal inspection, and SSE streaming
- Human-in-the-Loop approval inbox & decision resume
- Collaborative versioned artifacts (HTTP 409 optimistic concurrency)
- Outline-first workspace documents, GDPR Art. 17 memory erasure & schedules
- OpenAI-compatible `/v1/models` and `/v1/chat/completions` wrapper
"""

from __future__ import annotations

import json
import logging
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import parse_qs, urlparse

import substrate_engine as engine

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")
logger = logging.getLogger("sarrera.agents.http")

PORT = int(os.environ.get("PORT", "8003"))
SCHEDULER_POLL_SECONDS = int(os.environ.get("SCHEDULER_POLL_SECONDS", "30"))


def _extract_identity(headers: Any) -> Tuple[str, List[str], Optional[str]]:
    """Extract actor, groups, and optional Bearer token from Caddy/caller headers."""
    email = (headers.get("X-User-Email") or "").strip()
    name = (headers.get("X-User-Name") or "").strip()
    role = (headers.get("X-User-Role") or "").strip().lower()
    raw_groups = (headers.get("X-User-Groups") or "").strip()

    actor = email or name or "admin"
    groups = [g.strip() for g in raw_groups.split(",") if g.strip()] if raw_groups else []
    if role == "admin" and "admin" not in groups:
        groups.append("admin")
    if not email and not name and not groups:
        groups = ["admin"]

    auth_hdr = (headers.get("Authorization") or "").strip()
    bearer = None
    if auth_hdr.lower().startswith("bearer "):
        bearer = auth_hdr.split(" ", 1)[1].strip()
    return actor, groups, bearer


class AgentsHandler(BaseHTTPRequestHandler):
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

    def _read_json_body(self) -> Dict[str, Any]:
        length = int(self.headers.get("Content-Length") or "0")
        if length <= 0:
            return {}
        if length > 2 * 1024 * 1024:
            raise engine.SubstrateError("Request body exceeds 2 MiB limit", status=413)
        raw = self.rfile.read(length)
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except Exception:
            raise engine.SubstrateError("Invalid JSON request body", status=400)
        if not isinstance(parsed, dict):
            raise engine.SubstrateError("JSON payload must be an object", status=400)
        return parsed

    def _handle_error(self, exc: Exception) -> None:
        if isinstance(exc, engine.ArtifactConflictError):
            return self._send_json(409, exc.payload)
        if isinstance(exc, engine.SubstrateError):
            payload = dict(exc.payload) if exc.payload else {"error": exc.message}
            payload.setdefault("error", exc.message)
            return self._send_json(exc.status, payload)
        logger.exception("Unhandled error in ai-agents handler")
        return self._send_json(500, {"error": str(exc)})

    def do_OPTIONS(self) -> None:
        self.send_response(204)
        self.send_header("Allow", "GET, POST, OPTIONS")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        qs = parse_qs(parsed.query)

        try:
            if path == "/health" or path == "/":
                st = engine.get_status()
                return self._send_json(200, {
                    "status": "ok",
                    "service": "sarrera-agents",
                    "version": "1.12.0",
                    "zero_bypass": True,
                    "stats": st["stats"],
                })

            if path == "/status":
                return self._send_json(200, engine.get_status())

            if path == "/policy":
                return self._send_json(200, engine.get_policy())

            if path == "/agents":
                return self._send_json(200, {"agents": engine.list_agents()})

            if path == "/tools":
                return self._send_json(200, {"tools": list(engine.TOOL_CATALOG.values())})

            if path == "/connectors":
                return self._send_json(200, {"connectors": engine.list_connectors()})

            if path == "/runs":
                limit = int((qs.get("limit") or ["30"])[0])
                return self._send_json(200, {"runs": engine.list_runs(limit=limit)})

            if path.startswith("/runs/") and path.endswith("/stream"):
                parts = path.split("/")
                if len(parts) == 4:
                    run_id = parts[2]
                    run = engine.get_run(run_id)
                    if not run:
                        return self._send_json(404, {"error": f"Run '{run_id}' not found"})
                    return self._stream_run_sse(run)

            if path.startswith("/runs/"):
                run_id = path.split("/", 2)[2]
                run = engine.get_run(run_id)
                if not run:
                    return self._send_json(404, {"error": f"Run '{run_id}' not found"})
                return self._send_json(200, {"run": run})

            if path == "/approvals":
                status_filter = (qs.get("status") or [None])[0]
                return self._send_json(200, {"approvals": engine.list_approvals(status_filter=status_filter)})

            if path == "/artifacts":
                return self._send_json(200, {"artifacts": engine.list_artifacts()})

            if path.startswith("/artifacts/"):
                aid = path.split("/", 2)[2]
                art = engine.get_artifact(aid)
                if not art:
                    return self._send_json(404, {"error": f"Artifact '{aid}' not found"})
                return self._send_json(200, {"artifact": art})

            if path == "/documents":
                return self._send_json(200, {"documents": engine.list_documents()})

            if path.startswith("/documents/") and path.endswith("/outline"):
                parts = path.split("/")
                if len(parts) == 4:
                    return self._send_json(200, engine.get_document_outline(parts[2]))

            if path == "/memories":
                subj = (qs.get("subject") or [None])[0]
                q = (qs.get("q") or [""])[0]
                return self._send_json(200, {"memories": engine.list_memories(subject=subj, query=q)})

            if path == "/schedules":
                return self._send_json(200, {"schedules": engine.list_schedules()})

            if path == "/v1/models":
                agents = [a for a in engine.list_agents() if a["enabled"]]
                now = int(time.time())
                return self._send_json(200, {
                    "object": "list",
                    "data": [
                        {
                            "id": f"agent/{a['slug']}",
                            "object": "model",
                            "created": a["created_at"] or now,
                            "owned_by": "sarrera-agents",
                        }
                        for a in agents
                    ],
                })

            return self._send_json(404, {"error": f"Endpoint not found: {path}"})
        except Exception as exc:
            self._handle_error(exc)

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        actor, groups, bearer = _extract_identity(self.headers)

        try:
            body = self._read_json_body()

            if path == "/policy":
                updated = engine.update_policy(body, actor=actor)
                return self._send_json(200, {"status": "ok", "policy": updated})

            if path == "/agents":
                agent = engine.upsert_agent(body, actor=actor)
                return self._send_json(200, {"status": "ok", "agent": agent})

            if path == "/agents/delete":
                aid = str(body.get("id") or body.get("slug") or "").strip()
                deleted = engine.delete_agent(aid, actor=actor)
                return self._send_json(200 if deleted else 404, {"status": "deleted" if deleted else "not_found"})

            if path == "/connectors":
                conn = engine.upsert_connector(body, actor=actor)
                return self._send_json(200, {"status": "ok", "connector": conn})

            if path == "/connectors/delete":
                cid = str(body.get("id") or "").strip()
                deleted = engine.delete_connector(cid)
                return self._send_json(200 if deleted else 404, {"status": "deleted" if deleted else "not_found"})

            if path == "/runs":
                agent_ref = str(body.get("agent_id") or body.get("agent_slug") or "sarrera-analyst").strip()
                prompt = str(body.get("prompt") or "")
                dry_run = bool(body.get("dry_run", False))
                run = engine.start_run(
                    agent_ref=agent_ref,
                    prompt=prompt,
                    actor=str(body.get("actor") or actor),
                    user_groups=groups,
                    dry_run=dry_run,
                    bearer_token=bearer,
                    thread_id=body.get("thread_id"),
                    parent_thread_id=body.get("parent_thread_id"),
                )
                return self._send_json(200, {"status": "ok", "run": run})

            if path.startswith("/runs/") and path.endswith("/cancel"):
                parts = path.split("/")
                if len(parts) == 4:
                    run = engine.cancel_run(parts[2])
                    return self._send_json(200, {"status": "cancelled", "run": run})

            if path.startswith("/approvals/") and path.endswith("/decide"):
                parts = path.split("/")
                if len(parts) == 4:
                    res = engine.decide_approval(
                        approval_id=parts[2],
                        decision=str(body.get("decision") or ""),
                        decided_by=actor,
                        note=str(body.get("note") or ""),
                        bearer_token=bearer,
                    )
                    return self._send_json(200, {"status": "ok", **res})

            if path == "/artifacts":
                exp_raw = body.get("expected_version")
                art = engine.write_artifact(
                    artifact_id=body.get("id") or body.get("artifact_id"),
                    title=body.get("title"),
                    content=str(body.get("content") or ""),
                    author_id=actor,
                    author_type=str(body.get("author_type") or "human"),
                    expected_version=int(exp_raw) if exp_raw is not None else None,
                    mime_type=str(body.get("mime_type") or "text/markdown"),
                    summary=str(body.get("summary") or ""),
                )
                return self._send_json(200, {"status": "ok", "artifact": art})

            if path == "/documents":
                doc = engine.add_document(
                    title=str(body.get("title") or ""),
                    content=str(body.get("content") or ""),
                    owner=actor,
                    filename=str(body.get("filename") or ""),
                    mime_type=str(body.get("mime_type") or "text/markdown"),
                )
                return self._send_json(200, {"status": "ok", "document": doc})

            if path == "/documents/delete":
                did = str(body.get("id") or "").strip()
                deleted = engine.delete_document(did)
                return self._send_json(200 if deleted else 404, {"status": "deleted" if deleted else "not_found"})

            if path == "/memories":
                mem = engine.save_memory(
                    subject=str(body.get("subject") or actor),
                    fact=str(body.get("fact") or ""),
                    category=str(body.get("category") or "fact"),
                )
                return self._send_json(200, {"status": "ok", "memory": mem})

            if path == "/memories/delete":
                mid = str(body.get("id") or "").strip()
                deleted = engine.delete_memory(mid)
                return self._send_json(200 if deleted else 404, {"status": "deleted" if deleted else "not_found"})

            if path == "/memories/erase":
                subj = str(body.get("subject") or actor).strip()
                count = engine.erase_memories_for_subject(subj, actor=actor)
                return self._send_json(200, {"status": "erased", "subject": subj, "erased_count": count})

            if path == "/schedules":
                sched = engine.upsert_schedule(body, owner=actor)
                return self._send_json(200, {"status": "ok", "schedule": sched})

            if path == "/schedules/delete":
                sid = str(body.get("id") or "").strip()
                deleted = engine.delete_schedule(sid)
                return self._send_json(200 if deleted else 404, {"status": "deleted" if deleted else "not_found"})

            if path.startswith("/schedules/") and path.endswith("/trigger"):
                parts = path.split("/")
                if len(parts) == 4:
                    run = engine.trigger_schedule(parts[2], actor=actor, dry_run=bool(body.get("dry_run", False)))
                    return self._send_json(200, {"status": "triggered", "run": run})

            if path == "/v1/chat/completions":
                model_req = str(body.get("model") or "sarrera-analyst").strip()
                msgs = body.get("messages") or []
                prompt_parts = [str(m.get("content") or "") for m in msgs if isinstance(m, dict) and m.get("role") == "user"]
                prompt = "\n".join(p for p in prompt_parts if p).strip()
                if not prompt and msgs and isinstance(msgs[-1], dict):
                    prompt = str(msgs[-1].get("content") or "").strip()

                agents = engine.list_agents()
                target_agent = model_req
                if target_agent in ("sarrera-agent-default", "default", "") and agents:
                    target_agent = agents[0]["slug"]

                run = engine.start_run(
                    agent_ref=target_agent,
                    prompt=prompt,
                    actor=actor,
                    user_groups=groups,
                    dry_run=bool(body.get("dry_run", False)),
                    bearer_token=bearer,
                )
                return self._send_json(200, {
                    "id": f"chatcmpl-{run['id']}",
                    "object": "chat.completion",
                    "created": int(time.time()),
                    "model": f"agent/{run['agent_slug']}",
                    "choices": [
                        {
                            "index": 0,
                            "message": {"role": "assistant", "content": run["output"]},
                            "finish_reason": "stop" if run["status"] != "waiting_approval" else "tool_calls",
                        }
                    ],
                    "usage": {
                        "prompt_tokens": 0,
                        "completion_tokens": 0,
                        "total_tokens": run["total_tokens"],
                    },
                    "sarrera_substrate": {
                        "run_id": run["id"],
                        "status": run["status"],
                        "step_count": run["step_count"],
                        "tool_call_count": run["tool_call_count"],
                        "approvals": run["approvals"],
                    },
                })

            return self._send_json(404, {"error": f"Endpoint not found: {path}"})
        except Exception as exc:
            self._handle_error(exc)

    def _stream_run_sse(self, run: Dict[str, Any]) -> None:
        chunks = []
        for entry in run.get("journal") or []:
            evt = json.dumps({"type": "effect", "effect": entry}, ensure_ascii=False)
            chunks.append(f"event: effect\ndata: {evt}\n\n")
        final_evt = json.dumps({
            "type": "run_status",
            "run_id": run["id"],
            "status": run["status"],
            "output": run["output"],
            "approvals": run.get("approvals") or [],
        }, ensure_ascii=False)
        chunks.append(f"event: run_status\ndata: {final_evt}\n\n")
        payload = "".join(chunks).encode("utf-8")

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def _scheduler_loop() -> None:
    while True:
        time.sleep(SCHEDULER_POLL_SECONDS)
        try:
            engine.check_due_schedules()
        except Exception as exc:
            logger.debug("Scheduler tick error: %s", exc)


def main() -> None:
    engine.ensure_initialized()
    t = threading.Thread(target=_scheduler_loop, daemon=True)
    t.start()
    server = ThreadingHTTPServer(("0.0.0.0", PORT), AgentsHandler)
    logger.info("Sarrera Agent Substrate listening on 0.0.0.0:%d (inference=%s)", PORT, engine.INFERENCE_BASE_URL)
    server.serve_forever()


if __name__ == "__main__":
    main()
