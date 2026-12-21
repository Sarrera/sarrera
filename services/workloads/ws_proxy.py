"""Pure-stdlib HTTP & WebSocket reverse proxy for `/ws/<workload_id>/*`.

Supports standard HTTP requests and raw bidirectional TCP tunneling for
`Upgrade: websocket` (required by JupyterLab kernels and VS Code `code-server`).
"""

from __future__ import annotations

import http.client
import select
import socket
from http.server import BaseHTTPRequestHandler
from typing import Any, Dict

_HOP_BY_HOP = {
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
    "host",
}


def build_upstream_path(workload_id: str, full_path: str, preserve_base_path: bool) -> str:
    prefix = f"/ws/{workload_id}"
    if preserve_base_path:
        return full_path or "/"
    if full_path.startswith(prefix):
        stripped = full_path[len(prefix):]
        if not stripped:
            return "/"
        if stripped.startswith("?"):
            return f"/{stripped}"
        return stripped if stripped.startswith("/") else f"/{stripped}"
    return full_path or "/"


def proxy_websocket(
    handler: BaseHTTPRequestHandler,
    target_host: str,
    target_port: int,
    upstream_path: str,
    user_email: str,
) -> None:
    upstream = socket.create_connection((target_host, target_port), timeout=10.0)
    try:
        lines = [f"{handler.command} {upstream_path} HTTP/1.1", f"Host: {target_host}:{target_port}"]
        for k, v in handler.headers.items():
            if k.lower() in ("host", "x-user-email"):
                continue
            lines.append(f"{k}: {v}")
        if user_email:
            lines.append(f"X-User-Email: {user_email}")
        lines.append("")
        lines.append("")
        upstream.sendall("\r\n".join(lines).encode("latin-1"))

        client_sock = handler.connection
        upstream.setblocking(False)
        client_sock.setblocking(False)
        sockets = [client_sock, upstream]
        while True:
            readable, _, exceptional = select.select(sockets, [], sockets, 60.0)
            if exceptional or not readable:
                break
            for s in readable:
                try:
                    data = s.recv(65536)
                except (BlockingIOError, InterruptedError):
                    continue
                if not data:
                    return
                dst = upstream if s is client_sock else client_sock
                try:
                    dst.sendall(data)
                except OSError:
                    return
    finally:
        try:
            upstream.close()
        except OSError:
            pass


def proxy_http(
    handler: BaseHTTPRequestHandler,
    wl: Dict[str, Any],
    upstream_path: str,
    user_email: str,
    timeout: float = 30.0,
) -> None:
    target_host = str(wl.get("worker_host") or "").strip()
    target_port = int(wl.get("host_port") or 0)
    if not target_host or target_port <= 0:
        body = b'{"error":"Workspace endpoint is not ready"}'
        handler.send_response(503)
        handler.send_header("Content-Type", "application/json")
        handler.send_header("Content-Length", str(len(body)))
        handler.end_headers()
        handler.wfile.write(body)
        return

    upgrade = (handler.headers.get("Upgrade") or "").strip().lower()
    if upgrade == "websocket":
        return proxy_websocket(handler, target_host, target_port, upstream_path, user_email)

    req_headers: Dict[str, str] = {}
    for k, v in handler.headers.items():
        if k.lower() in _HOP_BY_HOP:
            continue
        req_headers[k] = v
    req_headers["Host"] = f"{target_host}:{target_port}"
    req_headers["X-Forwarded-Prefix"] = f"/ws/{wl['id']}"
    if user_email:
        req_headers["X-User-Email"] = user_email

    length = int(handler.headers.get("Content-Length") or "0")
    body_bytes = handler.rfile.read(length) if length > 0 else None

    conn = http.client.HTTPConnection(target_host, target_port, timeout=timeout)
    try:
        conn.request(handler.command, upstream_path, body=body_bytes, headers=req_headers)
        resp = conn.getresponse()
        resp_body = resp.read()
        handler.send_response(resp.status, resp.reason)
        for hk, hv in resp.getheaders():
            if hk.lower() in _HOP_BY_HOP or hk.lower() == "content-length":
                continue
            handler.send_header(hk, hv)
        handler.send_header("Content-Length", str(len(resp_body)))
        handler.end_headers()
        if handler.command != "HEAD":
            handler.wfile.write(resp_body)
    except Exception as exc:
        err = f'{{"error":"Upstream workspace unreachable: {str(exc)}"}}'.encode("utf-8")
        handler.send_response(502)
        handler.send_header("Content-Type", "application/json")
        handler.send_header("Content-Length", str(len(err)))
        handler.end_headers()
        handler.wfile.write(err)
    finally:
        conn.close()
