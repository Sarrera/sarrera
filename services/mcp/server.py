"""
Sarrera MCP Server (`sarrera-mcp-server`, v1.16.0)
==================================================

Zero-dependency (Python stdlib) Model Context Protocol (MCP) JSON-RPC 2.0 server
exposing Sarrera Control Plane operations to AI assistants (Claude Code, Cursor,
Antigravity, and Sarrera Agent Substrate).

Security model (inspired by NVIDIA Run:ai's `runai-mcp-server`):
- Read-only by default (`--allow-write-tools=false` / `SARRERA_ALLOW_WRITE_TOOLS=false`).
- Credentials are env-only for `stdio` (`SARRERA_API_TOKEN`); never accepted as CLI flags.
- `http` transport forwards inbound `Authorization: Bearer <token>` to Sarrera APIs.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Callable, Dict, List, Optional, Tuple

VERSION = "1.17.0"
PROTOCOL_VERSION = "2024-11-05"

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
    stream=sys.stderr,
)
logger = logging.getLogger("sarrera.mcp")


def _bool_env(name: str, default: bool = False) -> bool:
    val = os.environ.get(name, "").strip().lower()
    if not val:
        return default
    return val in ("1", "true", "yes", "on")


class SarreraClient:
    """Thin HTTP client talking to Sarrera via Caddy apex URL or direct internal service URLs."""

    def __init__(
        self,
        base_url: str = "",
        discovery_url: str = "",
        auth_url: str = "",
        agents_url: str = "",
        workloads_url: str = "",
        default_token: str = "",
        timeout: float = 8.0,
    ):
        self.base_url = (base_url or "").rstrip("/")
        self.discovery_url = (discovery_url or "").rstrip("/")
        self.auth_url = (auth_url or "").rstrip("/")
        self.agents_url = (agents_url or "").rstrip("/")
        self.workloads_url = (workloads_url or "").rstrip("/")
        self.default_token = (default_token or "").strip()
        self.timeout = timeout

    def _url_for(self, service: str, path: str) -> str:
        if service == "discovery":
            if self.discovery_url:
                return f"{self.discovery_url}{path}"
            return f"{self.base_url}/admin/discovery{path}"
        if service == "auth":
            if self.auth_url:
                return f"{self.auth_url}{path}"
            return f"{self.base_url}{path}"
        if service == "agents":
            if self.agents_url:
                return f"{self.agents_url}{path}"
            return f"{self.base_url}/admin/agents{path}"
        if service == "workloads":
            if self.workloads_url:
                return f"{self.workloads_url}{path}"
            return f"{self.base_url}/admin/workloads{path}"
        return f"{self.base_url}{path}"

    def request(
        self,
        method: str,
        service: str,
        path: str,
        body: Optional[Dict[str, Any]] = None,
        bearer_token: Optional[str] = None,
    ) -> Any:
        url = self._url_for(service, path)
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        tok = (bearer_token or self.default_token or "").strip()
        if tok:
            headers["Authorization"] = tok if tok.lower().startswith("bearer ") else f"Bearer {tok}"
        req = urllib.request.Request(url, data=data, method=method.upper(), headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                raw = resp.read().decode("utf-8") or "{}"
                return json.loads(raw)
        except urllib.error.HTTPError as exc:
            err_raw = exc.read().decode("utf-8", "ignore")
            raise RuntimeError(f"HTTP {exc.code} calling {method} {path}: {err_raw[:300]}") from exc
        except Exception as exc:
            raise RuntimeError(f"Failed calling {method} {url}: {exc}") from exc


ToolDef = Dict[str, Any]


def build_tool_registry(allow_write_tools: bool = False) -> Tuple[List[ToolDef], Dict[str, Tuple[bool, Callable[[SarreraClient, Dict[str, Any], Optional[str]], Any]]]]:
    """Returns (tool_schemas, handlers_map[name -> (is_write, fn)])."""
    specs: List[Tuple[ToolDef, bool, Callable[[SarreraClient, Dict[str, Any], Optional[str]], Any]]] = [
        # --- 12 Read-only tools (always exposed) ---
        (
            {
                "name": "get_cluster_health_summary",
                "description": "One-screen HEALTHY / DEGRADED / STUCK verdict per Node Pool with dominant blocker (offline nodes, pool saturated, scheduler stuck, oversubscribed quota, or high idle VRAM).",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "discovery", "/analytics/cluster-health", bearer_token=t),
        ),
        (
            {
                "name": "audit_quota_fairness",
                "description": "Audit Deserved vs Allocated vs Limit slots per (node pool, tier). Identifies STARVED and BORROWING tiers, reclaimable slots, and over-subscription.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "discovery", "/analytics/quota-fairness", bearer_token=t),
        ),
        (
            {
                "name": "get_vram_utilization_overview",
                "description": "Inspect idle models occupying VRAM without active traffic, P50/P95/P99 queue wait-time distribution, and org-unit efficiency ranking (WELL_UTILIZED / UNDER_UTILIZED / IDLE).",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "idle_threshold_sec": {"type": "integer", "description": "Seconds without traffic before flagging a loaded model as idle (default 600)."},
                    },
                },
            },
            False,
            lambda c, a, t: c.request(
                "GET",
                "discovery",
                f"/analytics/efficiency?idle_threshold_sec={int(a.get('idle_threshold_sec') or 600)}",
                bearer_token=t,
            ),
        ),
        (
            {
                "name": "list_node_pools",
                "description": "List configured Node Pools, host assignments, VRAM per node, and Deserved/Limit/Weight tier quotas.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "discovery", "/pools", bearer_token=t),
        ),
        (
            {
                "name": "list_hosts_inventory",
                "description": "List physical/virtual inference compute nodes (Ollama & Magnitude), reachability, latency, installed models, and loaded VRAM models.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "discovery", "/hosts", bearer_token=t),
        ),
        (
            {
                "name": "estimate_model_vram",
                "description": "Calculate estimated VRAM requirements (weights, KV cache, overhead) and host/pool compatibility before pulling a model.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "model_name": {"type": "string", "description": "Model name e.g. llama3.3:70b or qwen2.5-coder:32b"},
                        "params_b": {"type": "number", "description": "Optional explicit parameter count in billions"},
                        "quantization": {"type": "string", "description": "Quantization e.g. Q4_K_M, Q8_0, FP16"},
                        "context_length": {"type": "integer", "description": "Context window tokens (default 8192)"},
                    },
                    "required": ["model_name"],
                },
            },
            False,
            lambda c, a, t: c.request("POST", "discovery", "/models/size-estimate", body=a, bearer_token=t),
        ),
        (
            {
                "name": "evaluate_governance_policy",
                "description": "Evaluate effective 3-layer governance policy (Rules, Defaults, Imposed Assets) for a given user, groups, and tier.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "user_id": {"type": "string"},
                        "group_ids": {"type": "array", "items": {"type": "string"}},
                        "tier_id": {"type": "string"},
                    },
                },
            },
            False,
            lambda c, a, t: c.request("POST", "discovery", "/policies/evaluate", body=a, bearer_token=t),
        ),
        (
            {
                "name": "get_qos_status",
                "description": "Get live QoS saturation engine status: active inference slots, priority queue, counters, and per-tier concurrency limits.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "discovery", "/qos/status", bearer_token=t),
        ),
        (
            {
                "name": "get_guardrails_status",
                "description": "Get Pre-Inference Guardrails & Prompt DLP status, active rule count, block/redact/audit metrics, and recent incident metadata.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "discovery", "/guardrails/status", bearer_token=t),
        ),
        (
            {
                "name": "get_compliance_posture",
                "description": "Get live EU regulatory compliance posture across NIS2, DORA, CRA, RGPD, EUCS, ISO 27001, and ENS ALTA.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "auth", "/auth/compliance/status", bearer_token=t),
        ),
        (
            {
                "name": "list_reports",
                "description": "List asynchronous CSV reports (token consumption, efficiency, quota fairness, compliance SIEM) and their status.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "auth", "/auth/reports", bearer_token=t),
        ),
        (
            {
                "name": "list_service_accounts",
                "description": "List machine-to-machine Service Accounts metadata (tokens/hashes are never returned).",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "auth", "/auth/service-accounts", bearer_token=t),
        ),
        # --- 3 Write tools (EXPOSED ONLY when allow_write_tools=True) ---
        (
            {
                "name": "create_consumption_report",
                "description": "[WRITE] Trigger generation of an asynchronous CSV report.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "name": {"type": "string"},
                        "report_type": {"type": "string", "enum": ["token_consumption", "efficiency_utilization", "quota_fairness", "compliance_siem"]},
                        "description": {"type": "string"},
                        "group_filter": {"type": "string"},
                        "segment_by": {"type": "string", "enum": ["group", "user"]},
                    },
                    "required": ["name", "report_type"],
                },
            },
            True,
            lambda c, a, t: c.request("POST", "auth", "/auth/reports", body=a, bearer_token=t),
        ),
        (
            {
                "name": "publish_system_banner",
                "description": "[WRITE] Publish a global system notification banner visible in the Sarrera Portal.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "title": {"type": "string"},
                        "message": {"type": "string"},
                        "severity": {"type": "string", "enum": ["info", "warning", "critical"]},
                        "dismissible": {"type": "boolean"},
                        "expires_in_hours": {"type": "number"},
                    },
                    "required": ["title", "message"],
                },
            },
            True,
            lambda c, a, t: c.request("POST", "auth", "/auth/notifications/banners", body=a, bearer_token=t),
        ),
        (
            {
                "name": "simulate_qos_burst",
                "description": "[WRITE] Run a synthetic burst simulation through the QoS priority queue scheduler.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "count": {"type": "integer", "default": 4},
                        "model": {"type": "string", "default": "basic-coder"},
                        "duration_sec": {"type": "number", "default": 3.0},
                    },
                },
            },
            True,
            lambda c, a, t: c.request("POST", "discovery", "/qos/simulate", body=a, bearer_token=t),
        ),
        # --- Zero-K8s Workloads Tools (v1.17.0) ---
        (
            {
                "name": "list_workloads",
                "description": "List Zero-K8s AI Workloads (workspaces, training jobs, inference endpoints) with GPU/VRAM allocation and status.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "type": {"type": "string", "enum": ["workspace", "training", "inference"]},
                        "project_id": {"type": "string"},
                        "status": {"type": "string"},
                    },
                },
            },
            False,
            lambda c, a, t: c.request(
                "GET",
                "workloads",
                "/workloads" + (f"?{urllib.parse.urlencode({k: v for k, v in a.items() if v})}" if a else ""),
                bearer_token=t,
            ),
        ),
        (
            {
                "name": "get_workload_logs",
                "description": "Fetch recent container logs from a Sarrera Zero-K8s workload.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "workload_id": {"type": "string"},
                        "tail": {"type": "integer", "default": 120},
                    },
                    "required": ["workload_id"],
                },
            },
            False,
            lambda c, a, t: c.request(
                "GET",
                "workloads",
                f"/workloads/{urllib.parse.quote(str(a['workload_id']), safe='')}/logs?tail={int(a.get('tail') or 120)}",
                bearer_token=t,
            ),
        ),
        (
            {
                "name": "get_workloads_gpu_overview",
                "description": "Get worker GPU/VRAM telemetry (real or emulated) and per-project Deserved/Limit/Allocated fairness summary.",
                "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
            },
            False,
            lambda c, a, t: c.request("GET", "workloads", "/overview", bearer_token=t),
        ),
        (
            {
                "name": "control_workload",
                "description": "[WRITE] Pause, resume, or stop a Sarrera Zero-K8s workload.",
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "workload_id": {"type": "string"},
                        "action": {"type": "string", "enum": ["pause", "resume", "stop"]},
                    },
                    "required": ["workload_id", "action"],
                },
            },
            True,
            lambda c, a, t: c.request(
                "POST",
                "workloads",
                f"/workloads/{urllib.parse.quote(str(a['workload_id']), safe='')}/{a['action']}",
                body={},
                bearer_token=t,
            ),
        ),
    ]

    schemas: List[ToolDef] = []
    handlers: Dict[str, Tuple[bool, Callable[[SarreraClient, Dict[str, Any], Optional[str]], Any]]] = {}
    for schema, is_write, fn in specs:
        if is_write and not allow_write_tools:
            continue
        schemas.append(schema)
        handlers[schema["name"]] = (is_write, fn)
    return schemas, handlers


class MCPServerCore:
    def __init__(self, client: SarreraClient, allow_write_tools: bool = False):
        self.client = client
        self.allow_write_tools = bool(allow_write_tools)
        self.tool_schemas, self.tool_handlers = build_tool_registry(self.allow_write_tools)

    def handle_jsonrpc(self, msg: Dict[str, Any], bearer_token: Optional[str] = None) -> Optional[Dict[str, Any]]:
        msg_id = msg.get("id")
        method = str(msg.get("method") or "")
        params = msg.get("params") if isinstance(msg.get("params"), dict) else {}

        # Notifications have no id and expect no response
        if method.startswith("notifications/"):
            return None

        if method == "initialize":
            return {
                "jsonrpc": "2.0",
                "id": msg_id,
                "result": {
                    "protocolVersion": PROTOCOL_VERSION,
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": {
                        "name": "sarrera-mcp-server",
                        "version": VERSION,
                    },
                },
            }

        if method == "ping":
            return {"jsonrpc": "2.0", "id": msg_id, "result": {}}

        if method == "tools/list":
            return {
                "jsonrpc": "2.0",
                "id": msg_id,
                "result": {"tools": self.tool_schemas},
            }

        if method == "tools/call":
            name = str(params.get("name") or "")
            args = params.get("arguments") if isinstance(params.get("arguments"), dict) else {}
            if name not in self.tool_handlers:
                return {
                    "jsonrpc": "2.0",
                    "id": msg_id,
                    "error": {
                        "code": -32601,
                        "message": f"Tool '{name}' is not available (write tools enabled={self.allow_write_tools}).",
                    },
                }
            _, handler_fn = self.tool_handlers[name]
            try:
                result = handler_fn(self.client, args, bearer_token)
                return {
                    "jsonrpc": "2.0",
                    "id": msg_id,
                    "result": {
                        "content": [{"type": "text", "text": json.dumps(result, indent=2)}],
                        "isError": False,
                    },
                }
            except Exception as exc:
                return {
                    "jsonrpc": "2.0",
                    "id": msg_id,
                    "result": {
                        "content": [{"type": "text", "text": str(exc)}],
                        "isError": True,
                    },
                }

        return {
            "jsonrpc": "2.0",
            "id": msg_id,
            "error": {"code": -32601, "message": f"Method '{method}' not found"},
        }


def run_stdio_server(core: MCPServerCore) -> None:
    logger.info("sarrera-mcp-server v%s starting on stdio (allow_write_tools=%s)", VERSION, core.allow_write_tools)
    for line in sys.stdin:
        raw = line.strip()
        if not raw:
            continue
        try:
            msg = json.loads(raw)
        except json.JSONDecodeError as exc:
            resp = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": f"Parse error: {exc}"}}
            sys.stdout.write(json.dumps(resp) + "\n")
            sys.stdout.flush()
            continue
        resp = core.handle_jsonrpc(msg)
        if resp is not None:
            sys.stdout.write(json.dumps(resp) + "\n")
            sys.stdout.flush()


def create_http_server(core: MCPServerCore, listen_port: int = 8004, host: str = "0.0.0.0") -> ThreadingHTTPServer:
    class _MCPHandler(BaseHTTPRequestHandler):
        server_version = f"SarreraMCP/{VERSION}"

        def _send_json(self, status: int, data: Dict[str, Any]) -> None:
            raw = json.dumps(data).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:
            path = urllib.parse.urlparse(self.path).path.rstrip("/")
            if path in ("", "/health"):
                self._send_json(200, {
                    "status": "ok",
                    "service": "sarrera-mcp-server",
                    "version": VERSION,
                    "transport": "http",
                    "allow_write_tools": core.allow_write_tools,
                    "tools_count": len(core.tool_schemas),
                    "tools": [t["name"] for t in core.tool_schemas],
                })
                return
            self._send_json(404, {"error": "Not found"})

        def do_POST(self) -> None:
            path = urllib.parse.urlparse(self.path).path.rstrip("/")
            if path not in ("/mcp", ""):
                self._send_json(404, {"error": "Not found"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                msg = json.loads(self.rfile.read(length).decode("utf-8") or "{}")
            except Exception as exc:
                self._send_json(400, {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": str(exc)}})
                return
            auth_hdr = self.headers.get("Authorization", "").strip()
            bearer = auth_hdr[7:].strip() if auth_hdr.lower().startswith("bearer ") else None
            resp = core.handle_jsonrpc(msg, bearer_token=bearer)
            if resp is None:
                self.send_response(202)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            self._send_json(200, resp)

        def log_message(self, format: str, *args: Any) -> None:
            logger.debug("%s - %s", self.address_string(), format % args)

    return ThreadingHTTPServer((host, listen_port), _MCPHandler)


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Sarrera Control Plane MCP Server")
    parser.add_argument("--sarrera-url", default=os.environ.get("SARRERA_BASE_URL", "http://caddy:80"))
    parser.add_argument("--transport", choices=("stdio", "http"), default=os.environ.get("SARRERA_MCP_TRANSPORT", "stdio"))
    parser.add_argument("--listen-port", type=int, default=int(os.environ.get("SARRERA_MCP_LISTEN_PORT", "8004")))
    parser.add_argument("--allow-write-tools", action="store_true", default=_bool_env("SARRERA_ALLOW_WRITE_TOOLS", False))
    args = parser.parse_args(argv)

    client = SarreraClient(
        base_url=args.sarrera_url,
        discovery_url=os.environ.get("SARRERA_DISCOVERY_URL", ""),
        auth_url=os.environ.get("SARRERA_AUTH_URL", ""),
        agents_url=os.environ.get("SARRERA_AGENTS_URL", ""),
        workloads_url=os.environ.get("SARRERA_WORKLOADS_URL", ""),
        default_token=os.environ.get("SARRERA_API_TOKEN", ""),
    )
    core = MCPServerCore(client, allow_write_tools=args.allow_write_tools)

    if args.transport == "stdio":
        run_stdio_server(core)
        return 0

    srv = create_http_server(core, listen_port=args.listen_port)
    logger.info("sarrera-mcp-server v%s listening on :%d (http, allow_write_tools=%s)", VERSION, args.listen_port, core.allow_write_tools)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
