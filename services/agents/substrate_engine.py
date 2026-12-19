"""Sarrera Sovereign Agent Substrate Engine.

Zero-dependency (Python stdlib + sqlite3 WAL) durable agent runtime providing:
- Deterministic ReAct execution loop with SHA-256 Effect Journal idempotency
- Risk-tiered tool governance (ToolRisk) and Human-in-the-Loop DurableApproval
- Outline-first workspace document navigation (no full-context dumping)
- Collaborative versioned artifacts with optimistic concurrency (409 Conflict)
- Long-term subject memory with GDPR Art. 17 erasure
- SSRF-hardened MCP / HTTP connector calls
- Zero-bypass inference via Sarrera Discovery (DLP -> Smart Router -> QoS -> LiteLLM)
- Tamper-evident SIEM CEF:0 event reporting via Sarrera Auth
"""

from __future__ import annotations

import ast
import base64
import csv
import hashlib
import io
import ipaddress
import json
import logging
import operator
import os
import re
import secrets
import sqlite3
import threading
import time
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import urlparse

import document_intel as doc_intel
import sandbox_runner as sandbox

logger = logging.getLogger("sarrera.agents")

VERSION = "1.16.0"

AGENTS_DB_PATH = os.environ.get("AGENTS_DB_PATH", "/data/sarrera_agents.db")
ANALYTICS_DB_PATH = os.environ.get("ANALYTICS_DB_PATH", "/data/sarrera_analytics.db")
INFERENCE_BASE_URL = os.environ.get("INFERENCE_BASE_URL", "http://discovery:8001/v1").rstrip("/")
AUTH_HOST = os.environ.get("AUTH_HOST", "http://auth:8002").rstrip("/")
LITELLM_MASTER_KEY = os.environ.get("LITELLM_MASTER_KEY", "sk-master-platform-key-change-me")

_DB_LOCK = threading.RLock()
_INITIALIZED_PATHS: set = set()

RISK_RANKS = {
    "safe": 0,
    "moderate": 1,
    "destructive": 2,
}

THRESHOLD_RANKS = {
    "all": 0,
    "moderate": 1,
    "destructive": 2,
    "never": 3,
}

DEFAULT_POLICY: Dict[str, Any] = {
    "enabled": True,
    "default_model": "sarrera-auto",
    "default_approval_threshold": "destructive",
    "siem_enabled": True,
    "max_steps_cap": 12,
    "max_tool_calls_cap": 16,
    "max_tokens_cap": 64000,
    "max_cost_usd_cap": 10.0,
    "cost_per_1k_tokens_usd": 0.002,
    "max_inline_result_bytes": 4096,
    "context_compaction_chars": 16000,
    "egress_allowed_domains": [],
    "allow_external_connectors": True,
}


class SubstrateError(Exception):
    """Base domain error for Agent Substrate operations."""

    def __init__(self, message: str, status: int = 400, payload: Optional[Dict[str, Any]] = None):
        super().__init__(message)
        self.message = message
        self.status = status
        self.payload = payload or {}


class ArtifactConflictError(SubstrateError):
    """Raised on optimistic concurrency version mismatch (HTTP 409)."""

    def __init__(self, artifact_id: str, expected_version: int, latest_version: int, current_content: str):
        super().__init__(
            f"Artifact version conflict for '{artifact_id}': expected v{expected_version}, latest is v{latest_version}",
            status=409,
            payload={
                "error": "artifact_version_conflict",
                "artifact_id": artifact_id,
                "expected_version": expected_version,
                "latest_version": latest_version,
                "current_content": current_content,
            },
        )


# ==============================================================================
# TOOL CATALOG & SAFE AST / SSRF HELPERS
# ==============================================================================

TOOL_CATALOG: Dict[str, Dict[str, Any]] = {
    "calculator": {
        "name": "calculator",
        "risk": "safe",
        "idempotent": True,
        "description": "Evaluates deterministic arithmetic expressions safely using AST parsing.",
        "parameters": {
            "type": "object",
            "properties": {
                "expression": {"type": "string", "description": "Arithmetic expression e.g. '(1250 * 0.21) + 45'"},
            },
            "required": ["expression"],
        },
    },
    "document_outline": {
        "name": "document_outline",
        "risk": "safe",
        "idempotent": True,
        "description": "Returns the structured section outline of a workspace document without dumping full text.",
        "parameters": {
            "type": "object",
            "properties": {
                "document_id": {"type": "string", "description": "Target document ID (optional if listing)"},
            },
        },
    },
    "document_read_section": {
        "name": "document_read_section",
        "risk": "safe",
        "idempotent": True,
        "description": "Reads a single section by index from a workspace document.",
        "parameters": {
            "type": "object",
            "properties": {
                "document_id": {"type": "string"},
                "section_index": {"type": "integer", "default": 0},
            },
            "required": ["document_id"],
        },
    },
    "document_search": {
        "name": "document_search",
        "risk": "safe",
        "idempotent": True,
        "description": "Searches workspace documents for matching lines and returns concise snippets.",
        "parameters": {
            "type": "object",
            "properties": {
                "query": {"type": "string"},
            },
            "required": ["query"],
        },
    },
    "memory_search": {
        "name": "memory_search",
        "risk": "safe",
        "idempotent": True,
        "description": "Searches long-term governed memory facts for the current user subject.",
        "parameters": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "default": ""},
            },
        },
    },
    "memory_save": {
        "name": "memory_save",
        "risk": "moderate",
        "idempotent": False,
        "description": "Stores a durable fact into the user's long-term governed memory.",
        "parameters": {
            "type": "object",
            "properties": {
                "fact": {"type": "string"},
                "category": {"type": "string", "default": "preference"},
            },
            "required": ["fact"],
        },
    },
    "artifact_read": {
        "name": "artifact_read",
        "risk": "safe",
        "idempotent": True,
        "description": "Reads the latest version and metadata of a collaborative artifact.",
        "parameters": {
            "type": "object",
            "properties": {
                "artifact_id": {"type": "string"},
            },
            "required": ["artifact_id"],
        },
    },
    "artifact_write": {
        "name": "artifact_write",
        "risk": "moderate",
        "idempotent": False,
        "description": "Creates or updates a versioned collaborative artifact with optimistic concurrency.",
        "parameters": {
            "type": "object",
            "properties": {
                "artifact_id": {"type": "string"},
                "title": {"type": "string"},
                "content": {"type": "string"},
                "expected_version": {"type": "integer"},
                "summary": {"type": "string"},
            },
            "required": ["content"],
        },
    },
    "mcp_http_call": {
        "name": "mcp_http_call",
        "risk": "moderate",
        "idempotent": False,
        "description": "Invokes a registered SSRF-validated MCP/HTTP connector endpoint.",
        "parameters": {
            "type": "object",
            "properties": {
                "connector_id": {"type": "string"},
                "method": {"type": "string", "default": "tools/call"},
                "params": {"type": "object"},
            },
            "required": ["connector_id"],
        },
    },
    "change_ticket_exec": {
        "name": "change_ticket_exec",
        "risk": "destructive",
        "idempotent": False,
        "description": "Executes a governed production infrastructure or configuration change (requires Human Approval).",
        "parameters": {
            "type": "object",
            "properties": {
                "target": {"type": "string"},
                "action": {"type": "string"},
                "justification": {"type": "string"},
            },
            "required": ["target", "action"],
        },
    },
    "code_sandbox_eval": {
        "name": "code_sandbox_eval",
        "risk": "moderate",
        "idempotent": False,
        "description": "Executes AST-validated Python data analysis inside an isolated python -I subprocess. Supports data-by-reference input_handles mapped to DATA.",
        "parameters": {
            "type": "object",
            "properties": {
                "code": {"type": "string", "description": "Python snippet using safe math/statistics/json/csv modules and optional DATA dict"},
                "input_handles": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "Optional blob handles (e.g. handle://blob_xxx) injected as DATA dict without polluting LLM context",
                },
            },
            "required": ["code"],
        },
    },
    "sql_query_readonly": {
        "name": "sql_query_readonly",
        "risk": "safe",
        "idempotent": True,
        "description": "Executes a governed read-only SELECT query against registered analytics datasets (max 200 rows).",
        "parameters": {
            "type": "object",
            "properties": {
                "sql": {"type": "string", "description": "Read-only SELECT or WITH query"},
            },
            "required": ["sql"],
        },
    },
    "blob_inspect": {
        "name": "blob_inspect",
        "risk": "safe",
        "idempotent": True,
        "description": "Inspects an offloaded large tool result by handle/blob_id in bounded slices (data-by-reference).",
        "parameters": {
            "type": "object",
            "properties": {
                "handle": {"type": "string", "description": "Blob ID or handle://blob_... reference"},
                "offset": {"type": "integer", "default": 0},
                "limit": {"type": "integer", "default": 2000},
            },
            "required": ["handle"],
        },
    },
    "delegate_subagent": {
        "name": "delegate_subagent",
        "risk": "moderate",
        "idempotent": False,
        "description": "Delegates a focused subtask to a specialist Sarrera agent under a strict sub-budget.",
        "parameters": {
            "type": "object",
            "properties": {
                "target_agent": {"type": "string", "description": "Target agent slug (e.g. sarrera-analyst, sarrera-coder)"},
                "prompt": {"type": "string", "description": "Focused task prompt for the child agent"},
                "max_steps": {"type": "integer", "default": 4},
                "max_tokens": {"type": "integer", "default": 8000},
            },
            "required": ["target_agent", "prompt"],
        },
    },
}

_SAFE_BIN_OPS = {
    ast.Add: operator.add,
    ast.Sub: operator.sub,
    ast.Mult: operator.mul,
    ast.Div: operator.truediv,
    ast.FloorDiv: operator.floordiv,
    ast.Mod: operator.mod,
    ast.Pow: operator.pow,
}

_SAFE_UNARY_OPS = {
    ast.UAdd: operator.pos,
    ast.USub: operator.neg,
}

_SAFE_FUNCS = {
    "round": round,
    "abs": abs,
    "min": min,
    "max": max,
}


def safe_eval_math(expression: str) -> float:
    """Safely evaluate arithmetic expressions using ast without eval()."""
    expr = (expression or "").strip()
    if not expr or len(expr) > 256:
        raise ValueError("Expression must be 1..256 characters")
    node = ast.parse(expr, mode="eval")

    def _eval(n: ast.AST) -> Any:
        if isinstance(n, ast.Expression):
            return _eval(n.body)
        if isinstance(n, ast.Constant) and isinstance(n.value, (int, float)) and not isinstance(n.value, bool):
            return n.value
        if isinstance(n, ast.BinOp) and type(n.op) in _SAFE_BIN_OPS:
            left = _eval(n.left)
            right = _eval(n.right)
            if isinstance(n.op, ast.Pow) and abs(right) > 100:
                raise ValueError("Exponent out of safe bounds")
            return _SAFE_BIN_OPS[type(n.op)](left, right)
        if isinstance(n, ast.UnaryOp) and type(n.op) in _SAFE_UNARY_OPS:
            return _SAFE_UNARY_OPS[type(n.op)](_eval(n.operand))
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in _SAFE_FUNCS and not n.keywords:
            args = [_eval(a) for a in n.args]
            return _SAFE_FUNCS[n.func.id](*args)
        raise ValueError(f"Disallowed syntax in math expression: {type(n).__name__}")

    result = _eval(node)
    if isinstance(result, float) and result.is_integer():
        return int(result)
    return result


_BLOCKED_HOSTNAMES = {
    "localhost",
    "localhost.localdomain",
    "metadata.google.internal",
    "metadata.goog",
    "instance-data",
}


def validate_connector_url(url: str, check_egress_allowlist: bool = False) -> str:
    """Validate an external MCP/HTTP connector URL against SSRF vectors and optional egress allowlist."""
    raw = (url or "").strip()
    parsed = urlparse(raw)
    if parsed.scheme not in ("http", "https"):
        raise SubstrateError("Connector URL must use http:// or https://", status=400)
    if not parsed.netloc or not parsed.hostname:
        raise SubstrateError("Connector URL must include a valid hostname", status=400)
    if parsed.username or parsed.password:
        raise SubstrateError("Connector URL must not embed credentials", status=400)

    host = parsed.hostname.lower().strip(".")
    if host in _BLOCKED_HOSTNAMES or host.endswith(".localhost") or host.endswith(".internal"):
        raise SubstrateError(f"Blocked internal/metadata hostname: {host}", status=400)

    try:
        ip_obj = ipaddress.ip_address(host)
    except ValueError:
        ip_obj = None

    if ip_obj is not None:
        if ip_obj.is_loopback or ip_obj.is_link_local or ip_obj.is_unspecified or ip_obj.is_multicast:
            raise SubstrateError(f"Blocked non-routable or metadata IP address: {host}", status=400)
        if str(ip_obj) == "169.254.169.254":
            raise SubstrateError("Blocked cloud metadata endpoint", status=400)

    if check_egress_allowlist:
        allowed_domains = [
            str(d).strip().lower().lstrip(".")
            for d in (get_policy().get("egress_allowed_domains") or [])
            if str(d).strip()
        ]
        if allowed_domains:
            matched = any(host == dom or host.endswith("." + dom) for dom in allowed_domains)
            if not matched:
                emit_siem_event(
                    "AGENT_EGRESS_BLOCKED",
                    severity=7,
                    actor="system",
                    target=host,
                    outcome="BLOCKED",
                    detail=f"Egress host '{host}' not in egress_allowed_domains",
                )
                raise SubstrateError(
                    f"Egress blocked by allowlist policy for host '{host}'",
                    status=403,
                )

    return raw


def parse_document_outline(content: str) -> List[Dict[str, Any]]:
    """Build a section outline from Markdown/plain text lines without dumping full text."""
    lines = (content or "").splitlines()
    if not lines:
        return []

    headings: List[Tuple[int, int, str]] = []
    for idx, line in enumerate(lines, start=1):
        m = re.match(r"^(#{1,6})\s+(.+?)\s*$", line)
        if m:
            headings.append((idx, len(m.group(1)), m.group(2)))

    if not headings:
        chunk_size = 40
        sections = []
        for s_idx, start in enumerate(range(1, len(lines) + 1, chunk_size)):
            end = min(len(lines), start + chunk_size - 1)
            preview = lines[start - 1].strip()[:60] or f"Lines {start}-{end}"
            sections.append({
                "index": s_idx,
                "title": preview,
                "level": 1,
                "start_line": start,
                "end_line": end,
            })
        return sections

    sections = []
    for s_idx, (line_no, level, title) in enumerate(headings):
        next_start = headings[s_idx + 1][0] - 1 if s_idx + 1 < len(headings) else len(lines)
        sections.append({
            "index": s_idx,
            "title": title,
            "level": level,
            "start_line": line_no,
            "end_line": max(line_no, next_start),
        })
    return sections


def compute_effect_id(run_id: str, step_idx: int, tool_name: str, args: Dict[str, Any]) -> str:
    """Deterministic SHA-256 effect idempotency key for at-most-once replay."""
    canonical = json.dumps(
        {
            "run_id": run_id,
            "step_idx": int(step_idx),
            "tool_name": tool_name,
            "args": args or {},
        },
        sort_keys=True,
        separators=(",", ":"),
    )
    return "eff_" + hashlib.sha256(canonical.encode("utf-8")).hexdigest()[:24]


# ==============================================================================
# DATABASE & SEEDING
# ==============================================================================

def _db_path() -> str:
    return AGENTS_DB_PATH


def _connect() -> sqlite3.Connection:
    path = _db_path()
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    conn = sqlite3.connect(path, timeout=15.0, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA foreign_keys=ON;")
    return conn


def _analytics_connect() -> sqlite3.Connection:
    path = ANALYTICS_DB_PATH
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    conn = sqlite3.connect(path, timeout=15.0, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    return conn


def ensure_initialized() -> None:
    """Create schema and seed default substrate data idempotently."""
    path = _db_path()
    with _DB_LOCK:
        if path in _INITIALIZED_PATHS and os.path.exists(path):
            return
        conn = _connect()
        try:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS config (
                    key TEXT PRIMARY KEY,
                    value_json TEXT NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS agents (
                    id TEXT PRIMARY KEY,
                    slug TEXT UNIQUE NOT NULL,
                    name TEXT NOT NULL,
                    description TEXT NOT NULL,
                    model TEXT NOT NULL,
                    system_prompt TEXT NOT NULL,
                    allowed_tools_json TEXT NOT NULL,
                    approval_threshold TEXT NOT NULL,
                    max_steps INTEGER NOT NULL,
                    max_tool_calls INTEGER NOT NULL,
                    max_tokens_per_run INTEGER NOT NULL,
                    allowed_groups_json TEXT NOT NULL,
                    enabled INTEGER NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS connectors (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    base_url TEXT NOT NULL,
                    risk TEXT NOT NULL,
                    auth_header TEXT NOT NULL,
                    enabled INTEGER NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS runs (
                    id TEXT PRIMARY KEY,
                    thread_id TEXT NOT NULL,
                    parent_thread_id TEXT,
                    agent_id TEXT NOT NULL,
                    agent_slug TEXT NOT NULL,
                    actor TEXT NOT NULL,
                    user_groups_json TEXT NOT NULL,
                    prompt TEXT NOT NULL,
                    status TEXT NOT NULL,
                    output TEXT NOT NULL,
                    error TEXT NOT NULL,
                    model_used TEXT NOT NULL,
                    step_count INTEGER NOT NULL,
                    tool_call_count INTEGER NOT NULL,
                    total_tokens INTEGER NOT NULL,
                    dry_run INTEGER NOT NULL,
                    state_json TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS effect_journal (
                    effect_id TEXT PRIMARY KEY,
                    run_id TEXT NOT NULL,
                    step_idx INTEGER NOT NULL,
                    tool_name TEXT NOT NULL,
                    risk TEXT NOT NULL,
                    args_json TEXT NOT NULL,
                    result_json TEXT NOT NULL,
                    status TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS approvals (
                    id TEXT PRIMARY KEY,
                    run_id TEXT NOT NULL,
                    effect_id TEXT NOT NULL,
                    agent_slug TEXT NOT NULL,
                    actor TEXT NOT NULL,
                    tool_name TEXT NOT NULL,
                    risk TEXT NOT NULL,
                    args_preview TEXT NOT NULL,
                    status TEXT NOT NULL,
                    decided_by TEXT,
                    decision_note TEXT,
                    created_at INTEGER NOT NULL,
                    decided_at INTEGER
                );
                CREATE TABLE IF NOT EXISTS artifacts (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    mime_type TEXT NOT NULL,
                    owner TEXT NOT NULL,
                    current_version INTEGER NOT NULL,
                    content TEXT NOT NULL,
                    updated_by TEXT NOT NULL,
                    updated_by_type TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS artifact_versions (
                    id TEXT PRIMARY KEY,
                    artifact_id TEXT NOT NULL,
                    version INTEGER NOT NULL,
                    parent_version INTEGER NOT NULL,
                    author_id TEXT NOT NULL,
                    author_type TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    content TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS documents (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    filename TEXT NOT NULL,
                    mime_type TEXT NOT NULL,
                    owner TEXT NOT NULL,
                    content TEXT NOT NULL,
                    outline_json TEXT NOT NULL,
                    char_count INTEGER NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS memories (
                    id TEXT PRIMARY KEY,
                    subject TEXT NOT NULL,
                    category TEXT NOT NULL,
                    fact TEXT NOT NULL,
                    source_run_id TEXT,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS schedules (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    agent_id TEXT NOT NULL,
                    prompt TEXT NOT NULL,
                    owner TEXT NOT NULL,
                    interval_minutes INTEGER NOT NULL,
                    enabled INTEGER NOT NULL,
                    last_run_at INTEGER,
                    next_run_at INTEGER NOT NULL,
                    last_run_id TEXT,
                    last_status TEXT,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS document_chunks (
                    id TEXT PRIMARY KEY,
                    document_id TEXT NOT NULL,
                    section_index INTEGER NOT NULL,
                    section_title TEXT NOT NULL,
                    text TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS datasets (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    table_name TEXT UNIQUE NOT NULL,
                    description TEXT NOT NULL,
                    columns_json TEXT NOT NULL,
                    row_count INTEGER NOT NULL,
                    owner TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS run_events (
                    run_id TEXT NOT NULL,
                    seq INTEGER NOT NULL,
                    kind TEXT NOT NULL,
                    payload_json TEXT NOT NULL DEFAULT '{}',
                    ts INTEGER NOT NULL,
                    PRIMARY KEY (run_id, seq)
                );
                CREATE TABLE IF NOT EXISTS tool_blobs (
                    id TEXT PRIMARY KEY,
                    run_id TEXT NOT NULL,
                    tool_name TEXT NOT NULL,
                    byte_size INTEGER NOT NULL,
                    content TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );
                """
            )
            doc_cols = {r["name"] for r in conn.execute("PRAGMA table_info(documents)").fetchall()}
            for col_name, col_def in (
                ("s3_uri", "TEXT DEFAULT ''"),
                ("needs_ocr", "INTEGER DEFAULT 0"),
                ("format", "TEXT DEFAULT 'md'"),
            ):
                if col_name not in doc_cols:
                    conn.execute(f"ALTER TABLE documents ADD COLUMN {col_name} {col_def}")
            agent_cols = {r["name"] for r in conn.execute("PRAGMA table_info(agents)").fetchall()}
            if "max_cost_usd" not in agent_cols:
                conn.execute("ALTER TABLE agents ADD COLUMN max_cost_usd REAL DEFAULT 2.0")
            run_cols = {r["name"] for r in conn.execute("PRAGMA table_info(runs)").fetchall()}
            for col_name, col_def in (
                ("parent_run_id", "TEXT DEFAULT ''"),
                ("estimated_cost_usd", "REAL DEFAULT 0.0"),
                ("compaction_count", "INTEGER DEFAULT 0"),
                ("bytes_compacted", "INTEGER DEFAULT 0"),
            ):
                if col_name not in run_cols:
                    conn.execute(f"ALTER TABLE runs ADD COLUMN {col_name} {col_def}")
            now = int(time.time())
            row = conn.execute("SELECT value_json FROM config WHERE key = 'policy'").fetchone()
            if row is None:
                conn.execute(
                    "INSERT INTO config (key, value_json, updated_at) VALUES (?, ?, ?)",
                    ("policy", json.dumps(DEFAULT_POLICY), now),
                )

            agent_count = conn.execute("SELECT COUNT(*) FROM agents").fetchone()[0]
            if agent_count == 0:
                seeds = [
                    (
                        "agt_analyst",
                        "sarrera-analyst",
                        "Sarrera Analyst",
                        "Analista documental y de conocimiento con navegación por esquema (OKF), memoria y artefactos versionados.",
                        "sarrera-auto",
                        "Eres Sarrera Analyst. Usa document_outline antes de leer secciones concretas y guarda entregables como artefactos versionados.",
                        ["calculator", "document_outline", "document_read_section", "document_search", "memory_search", "memory_save", "artifact_read", "artifact_write", "sql_query_readonly", "blob_inspect"],
                        "destructive",
                        8,
                        10,
                        32000,
                        2.0,
                        [],
                    ),
                    (
                        "agt_coder",
                        "sarrera-coder",
                        "Sarrera Engineering Agent",
                        "Agente de ingeniería gobernado que redacta especificaciones y código versionado evitando conflictos de edición.",
                        "sarrera-auto",
                        "Eres Sarrera Coder. Lee documentos por secciones, calcula métricas con precisión y versiona código en artefactos.",
                        ["calculator", "document_outline", "document_read_section", "artifact_read", "artifact_write", "memory_search", "code_sandbox_eval", "sql_query_readonly", "blob_inspect"],
                        "destructive",
                        10,
                        12,
                        48000,
                        2.0,
                        [],
                    ),
                    (
                        "agt_ops",
                        "sarrera-ops",
                        "Sarrera Ops & Approvals",
                        "Agente operativo con conectores MCP y acciones de cambio sujetas a aprobación humana (Human-in-the-Loop).",
                        "sarrera-auto",
                        "Eres Sarrera Ops. Toda acción moderada o destructiva debe respetar los gates de aprobación humana y la trazabilidad SIEM.",
                        ["calculator", "document_outline", "memory_search", "artifact_write", "mcp_http_call", "change_ticket_exec"],
                        "moderate",
                        8,
                        8,
                        32000,
                        2.0,
                        [],
                    ),
                ]
                for aid, slug, name, desc, model, sys_p, tools, thresh, ms, mtc, mtok, mcost, groups in seeds:
                    conn.execute(
                        """
                        INSERT INTO agents (
                            id, slug, name, description, model, system_prompt,
                            allowed_tools_json, approval_threshold, max_steps,
                            max_tool_calls, max_tokens_per_run, max_cost_usd, allowed_groups_json,
                            enabled, created_at, updated_at
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
                        """,
                        (aid, slug, name, desc, model, sys_p, json.dumps(tools), thresh, ms, mtc, mtok, mcost, json.dumps(groups), now, now),
                    )

            sup_flag = conn.execute("SELECT value_json FROM config WHERE key = 'seed_v1_14_supervisor'").fetchone()
            if sup_flag is None:
                conn.execute(
                    """
                    INSERT OR IGNORE INTO agents (
                        id, slug, name, description, model, system_prompt,
                        allowed_tools_json, approval_threshold, max_steps,
                        max_tool_calls, max_tokens_per_run, max_cost_usd, allowed_groups_json,
                        enabled, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
                    """,
                    (
                        "agt_supervisor",
                        "sarrera-supervisor",
                        "Sarrera Supervisor Orchestrator",
                        "Agente orquestador jerárquico que delega subtareas a especialistas bajo sub-presupuestos estrictos.",
                        "sarrera-auto",
                        "Eres Sarrera Supervisor. Descompón tareas complejas delegando subtareas acotadas mediante delegate_subagent y consolida entregables versionados.",
                        json.dumps(["delegate_subagent", "document_outline", "memory_search", "artifact_read", "artifact_write"]),
                        "destructive",
                        10,
                        12,
                        48000,
                        2.0,
                        json.dumps([]),
                        now,
                        now,
                    ),
                )
                conn.execute(
                    "INSERT INTO config (key, value_json, updated_at) VALUES ('seed_v1_14_supervisor', 'true', ?)",
                    (now,),
                )

            doc_count = conn.execute("SELECT COUNT(*) FROM documents").fetchone()[0]
            if doc_count == 0:
                sample_doc = (
                    "# Sarrera Enterprise Runbook\n\n"
                    "## 1. Perimeter Security & Zero-Bypass\n"
                    "All inference traffic passes through ai-discovery:8001/v1 where Guardrails DLP inspects prompts.\n\n"
                    "## 2. Smart Model Router & QoS\n"
                    "Use virtual model sarrera-auto to dispatch to GPU Premium or Entry clusters based on complexity.\n\n"
                    "## 3. NIS2 & ENS ALTA Compliance\n"
                    "Every authentication, DLP block, and Agent Approval decision is chained in SHA-256 SIEM CEF:0 logs.\n"
                )
                outline = parse_document_outline(sample_doc)
                conn.execute(
                    """
                    INSERT INTO documents (id, title, filename, mime_type, owner, content, outline_json, char_count, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        "doc_runbook",
                        "Sarrera Enterprise Runbook",
                        "sarrera-runbook.md",
                        "text/markdown",
                        "admin",
                        sample_doc,
                        json.dumps(outline),
                        len(sample_doc),
                        now,
                    ),
                )
                for ch in doc_intel.chunk_markdown(sample_doc, outline):
                    conn.execute(
                        "INSERT INTO document_chunks (id, document_id, section_index, section_title, text, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                        (f"chk_{secrets.token_hex(6)}", "doc_runbook", ch["section_index"], ch["section_title"], ch["text"], now),
                    )

            ds_count = conn.execute("SELECT COUNT(*) FROM datasets").fetchone()[0]
            if ds_count == 0:
                sample_csv = (
                    "node,tier,requests,avg_latency_ms,blocked_dlp\n"
                    "sarrera-node-2,tier-premium,1420,185,4\n"
                    "sarrera-node-2,tier-standard,980,210,7\n"
                    "sarrera-node-3,tier-basic,650,340,2\n"
                )
                _seed_dataset_locked(
                    conn,
                    dataset_id="ds_seed_sla",
                    name="Sarrera SLA Metrics",
                    table_name="ds_sarrera_sla_metrics",
                    csv_content=sample_csv,
                    description="Sample governed telemetry dataset for read-only SQL analytics",
                    owner="admin",
                    now=now,
                )

            conn.commit()
            _INITIALIZED_PATHS.add(path)
        finally:
            conn.close()


def reset_init_cache() -> None:
    """Test helper to clear cached initialization paths after changing AGENTS_DB_PATH."""
    with _DB_LOCK:
        _INITIALIZED_PATHS.clear()


# ==============================================================================
# SIEM AUDIT INTEGRATION
# ==============================================================================

def emit_siem_event(
    event_type: str,
    severity: int = 5,
    actor: str = "system",
    target: str = "sarrera-agents",
    outcome: str = "LOGGED",
    detail: str = "",
    details: Optional[Dict[str, Any]] = None,
) -> bool:
    """Dispatch a tamper-evident CEF:0 event to Sarrera Auth SIEM (best-effort)."""
    policy = get_policy()
    if not policy.get("siem_enabled", True) or not AUTH_HOST:
        return False

    payload = json.dumps({
        "event_type": event_type,
        "severity": severity,
        "actor": actor or "system",
        "target": target,
        "outcome": outcome,
        "framework": "NIS2 Art.21 / DORA / EU AI Act Art.12 / ENS ALTA",
        "detail": detail[:240],
        "details": details or {},
    }).encode("utf-8")

    req = urllib.request.Request(
        f"{AUTH_HOST}/auth/compliance/internal-event",
        data=payload,
        method="POST",
        headers={
            "Content-Type": "application/json",
            "X-Sarrera-Internal-Key": LITELLM_MASTER_KEY,
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=2.5) as resp:
            return 200 <= resp.status < 300
    except Exception as exc:
        logger.debug("SIEM event dispatch skipped/failed (%s): %s", event_type, exc)
        return False


def _dispatch_ops_notification(
    event_type: str,
    title: str,
    message: str,
    severity: str = "warning",
    metadata: Optional[Dict[str, Any]] = None,
) -> bool:
    """Best-effort notification push to ai-auth multi-channel notifications."""
    if not AUTH_HOST:
        return False
    payload = json.dumps({
        "event_type": event_type,
        "title": title,
        "message": message,
        "severity": severity,
        "metadata": metadata or {},
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{AUTH_HOST}/auth/notifications/internal-dispatch",
        data=payload,
        method="POST",
        headers={
            "Content-Type": "application/json",
            "X-Sarrera-Internal-Key": LITELLM_MASTER_KEY,
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=1.5) as resp:
            return 200 <= resp.status < 300
    except Exception as exc:
        logger.debug("Ops notification skipped (%s): %s", event_type, exc)
        return False


def _fetch_effective_governance_policy(user_id: str, user_groups: Optional[List[str]]) -> Dict[str, Any]:
    """Best-effort fetch of 3-layer governance policy (Rules/Defaults/Imposed Assets) from ai-discovery."""
    disc_host = os.environ.get("DISCOVERY_HOST", "").rstrip("/")
    if not disc_host:
        return {}
    payload = json.dumps({
        "user_id": user_id or "",
        "group_ids": list(user_groups or []),
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{disc_host}/policies/evaluate",
        data=payload,
        method="POST",
        headers={"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=1.2) as resp:
            return json.loads(resp.read().decode("utf-8") or "{}")
    except Exception:
        return {}


# ==============================================================================
# POLICY, AGENTS & CONNECTORS CRUD
# ==============================================================================

def get_policy() -> Dict[str, Any]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT value_json FROM config WHERE key = 'policy'").fetchone()
            merged = dict(DEFAULT_POLICY)
            if row:
                merged.update(json.loads(row["value_json"]))
            return merged
        finally:
            conn.close()


def update_policy(patch: Dict[str, Any], actor: str = "admin") -> Dict[str, Any]:
    ensure_initialized()
    with _DB_LOCK:
        current = get_policy()
        for key in ("enabled", "siem_enabled", "allow_external_connectors"):
            if key in patch:
                current[key] = bool(patch[key])
        if "default_model" in patch and str(patch["default_model"]).strip():
            current["default_model"] = str(patch["default_model"]).strip()
        if "default_approval_threshold" in patch:
            thr = str(patch["default_approval_threshold"]).strip().lower()
            if thr not in THRESHOLD_RANKS:
                raise SubstrateError(f"Invalid approval threshold: {thr}")
            current["default_approval_threshold"] = thr
        for int_key, lo, hi in (
            ("max_steps_cap", 1, 50),
            ("max_tool_calls_cap", 1, 100),
            ("max_tokens_cap", 512, 500000),
            ("max_inline_result_bytes", 256, 65536),
            ("context_compaction_chars", 2000, 120000),
        ):
            if int_key in patch:
                val = int(patch[int_key])
                current[int_key] = max(lo, min(hi, val))
        for float_key, lo_f, hi_f in (
            ("max_cost_usd_cap", 0.05, 500.0),
            ("cost_per_1k_tokens_usd", 0.0, 1.0),
        ):
            if float_key in patch:
                current[float_key] = round(max(lo_f, min(hi_f, float(patch[float_key]))), 6)
        if "egress_allowed_domains" in patch:
            raw_doms = patch["egress_allowed_domains"]
            if isinstance(raw_doms, str):
                raw_doms = [d.strip() for d in raw_doms.split(",")]
            if isinstance(raw_doms, list):
                current["egress_allowed_domains"] = [
                    str(d).strip().lower().lstrip(".")
                    for d in raw_doms
                    if str(d).strip()
                ]

        now = int(time.time())
        conn = _connect()
        try:
            conn.execute(
                "INSERT INTO config (key, value_json, updated_at) VALUES ('policy', ?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at",
                (json.dumps(current), now),
            )
            conn.commit()
        finally:
            conn.close()
    emit_siem_event("AGENT_POLICY_UPDATED", severity=4, actor=actor, outcome="UPDATED", detail="Global substrate policy updated")
    return current


def _row_to_agent(row: sqlite3.Row) -> Dict[str, Any]:
    keys = row.keys()
    raw_cost = row["max_cost_usd"] if "max_cost_usd" in keys and row["max_cost_usd"] is not None else 2.0
    return {
        "id": row["id"],
        "slug": row["slug"],
        "name": row["name"],
        "description": row["description"],
        "model": row["model"],
        "system_prompt": row["system_prompt"],
        "allowed_tools": json.loads(row["allowed_tools_json"]),
        "approval_threshold": row["approval_threshold"],
        "max_steps": row["max_steps"],
        "max_tool_calls": row["max_tool_calls"],
        "max_tokens_per_run": row["max_tokens_per_run"],
        "max_cost_usd": float(raw_cost),
        "allowed_groups": json.loads(row["allowed_groups_json"]),
        "enabled": bool(row["enabled"]),
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
    }


def list_agents() -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute("SELECT * FROM agents ORDER BY created_at ASC").fetchall()
            return [_row_to_agent(r) for r in rows]
        finally:
            conn.close()


def get_agent(agent_ref: str) -> Optional[Dict[str, Any]]:
    ensure_initialized()
    ref = (agent_ref or "").strip()
    if ref.startswith("agent/"):
        ref = ref[len("agent/"):]
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT * FROM agents WHERE id = ? OR slug = ?", (ref, ref)).fetchone()
            return _row_to_agent(row) if row else None
        finally:
            conn.close()


def upsert_agent(data: Dict[str, Any], actor: str = "admin") -> Dict[str, Any]:
    ensure_initialized()
    policy = get_policy()
    name = str(data.get("name") or "").strip()
    slug = str(data.get("slug") or "").strip().lower()
    if not slug and name:
        slug = re.sub(r"[^a-z0-9-]+", "-", name.lower()).strip("-")
    if not slug or not name:
        raise SubstrateError("Both 'name' and 'slug' are required")

    threshold = str(data.get("approval_threshold") or policy["default_approval_threshold"]).strip().lower()
    if threshold not in THRESHOLD_RANKS:
        raise SubstrateError(f"Invalid approval_threshold '{threshold}'")

    raw_tools = data.get("allowed_tools") or ["calculator", "document_outline", "document_read_section"]
    allowed_tools = [str(t) for t in raw_tools if str(t) in TOOL_CATALOG]

    max_steps = max(1, min(int(policy["max_steps_cap"]), int(data.get("max_steps") or 8)))
    max_tool_calls = max(1, min(int(policy["max_tool_calls_cap"]), int(data.get("max_tool_calls") or 10)))
    max_tokens = max(256, min(int(policy["max_tokens_cap"]), int(data.get("max_tokens_per_run") or 32000)))
    max_cost_cap = float(policy.get("max_cost_usd_cap", 10.0))
    raw_cost = data.get("max_cost_usd")
    max_cost_usd = round(max(0.01, min(max_cost_cap, float(raw_cost if raw_cost is not None else 2.0))), 4)
    allowed_groups = [str(g).strip() for g in (data.get("allowed_groups") or []) if str(g).strip()]
    enabled = 1 if data.get("enabled", True) else 0
    model = str(data.get("model") or policy["default_model"]).strip()
    description = str(data.get("description") or "").strip()
    system_prompt = str(data.get("system_prompt") or f"You are {name}, a governed Sarrera agent.").strip()

    now = int(time.time())
    with _DB_LOCK:
        conn = _connect()
        try:
            existing = None
            if data.get("id"):
                existing = conn.execute("SELECT * FROM agents WHERE id = ?", (str(data["id"]),)).fetchone()
            if existing is None:
                existing = conn.execute("SELECT * FROM agents WHERE slug = ?", (slug,)).fetchone()

            if existing:
                agent_id = existing["id"]
                conn.execute(
                    """
                    UPDATE agents SET slug = ?, name = ?, description = ?, model = ?, system_prompt = ?,
                        allowed_tools_json = ?, approval_threshold = ?, max_steps = ?,
                        max_tool_calls = ?, max_tokens_per_run = ?, max_cost_usd = ?, allowed_groups_json = ?,
                        enabled = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    (
                        slug, name, description, model, system_prompt,
                        json.dumps(allowed_tools), threshold, max_steps,
                        max_tool_calls, max_tokens, max_cost_usd, json.dumps(allowed_groups),
                        enabled, now, agent_id,
                    ),
                )
            else:
                agent_id = "agt_" + secrets.token_hex(6)
                conn.execute(
                    """
                    INSERT INTO agents (
                        id, slug, name, description, model, system_prompt,
                        allowed_tools_json, approval_threshold, max_steps,
                        max_tool_calls, max_tokens_per_run, max_cost_usd, allowed_groups_json,
                        enabled, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        agent_id, slug, name, description, model, system_prompt,
                        json.dumps(allowed_tools), threshold, max_steps,
                        max_tool_calls, max_tokens, max_cost_usd, json.dumps(allowed_groups),
                        enabled, now, now,
                    ),
                )
            conn.commit()
            row = conn.execute("SELECT * FROM agents WHERE id = ?", (agent_id,)).fetchone()
            emit_siem_event("AGENT_CONFIG_SAVED", severity=4, actor=actor, target=slug, outcome="SAVED")
            return _row_to_agent(row)
        finally:
            conn.close()


def delete_agent(agent_id: str, actor: str = "admin") -> bool:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            cur = conn.execute("DELETE FROM agents WHERE id = ? OR slug = ?", (agent_id, agent_id))
            conn.commit()
            deleted = cur.rowcount > 0
        finally:
            conn.close()
    if deleted:
        emit_siem_event("AGENT_DELETED", severity=5, actor=actor, target=agent_id, outcome="DELETED")
    return deleted


def list_connectors() -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute("SELECT * FROM connectors ORDER BY created_at DESC").fetchall()
            return [
                {
                    "id": r["id"],
                    "name": r["name"],
                    "kind": r["kind"],
                    "base_url": r["base_url"],
                    "risk": r["risk"],
                    "has_auth_header": bool(r["auth_header"]),
                    "auth_mode": "keyless_gateway_injected" if bool(r["auth_header"]) else "none",
                    "enabled": bool(r["enabled"]),
                    "created_at": r["created_at"],
                }
                for r in rows
            ]
        finally:
            conn.close()


def upsert_connector(data: Dict[str, Any], actor: str = "admin") -> Dict[str, Any]:
    ensure_initialized()
    name = str(data.get("name") or "").strip()
    kind = str(data.get("kind") or "mcp_http").strip()
    base_url = validate_connector_url(str(data.get("base_url") or ""))
    risk = str(data.get("risk") or "moderate").strip().lower()
    if risk not in RISK_RANKS:
        raise SubstrateError(f"Invalid connector risk '{risk}'")
    if not name:
        raise SubstrateError("Connector 'name' is required")
    auth_header = str(data.get("auth_header") or "").strip()
    enabled = 1 if data.get("enabled", True) else 0
    cid = str(data.get("id") or f"con_{secrets.token_hex(6)}")
    now = int(time.time())

    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                INSERT INTO connectors (id, name, kind, base_url, risk, auth_header, enabled, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    kind = excluded.kind,
                    base_url = excluded.base_url,
                    risk = excluded.risk,
                    auth_header = CASE WHEN excluded.auth_header = '' THEN connectors.auth_header ELSE excluded.auth_header END,
                    enabled = excluded.enabled
                """,
                (cid, name, kind, base_url, risk, auth_header, enabled, now),
            )
            conn.commit()
            row = conn.execute("SELECT * FROM connectors WHERE id = ?", (cid,)).fetchone()
            emit_siem_event("AGENT_CONNECTOR_SAVED", severity=5, actor=actor, target=name, outcome="SAVED", details={"base_url": base_url, "risk": risk})
            return {
                "id": row["id"],
                "name": row["name"],
                "kind": row["kind"],
                "base_url": row["base_url"],
                "risk": row["risk"],
                "has_auth_header": bool(row["auth_header"]),
                "auth_mode": "keyless_gateway_injected" if bool(row["auth_header"]) else "none",
                "enabled": bool(row["enabled"]),
                "created_at": row["created_at"],
            }
        finally:
            conn.close()


def delete_connector(connector_id: str) -> bool:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            cur = conn.execute("DELETE FROM connectors WHERE id = ?", (connector_id,))
            conn.commit()
            return cur.rowcount > 0
        finally:
            conn.close()


# ==============================================================================
# COLLABORATIVE ARTIFACTS, DOCUMENTS & GDPR MEMORY
# ==============================================================================

def list_artifacts() -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute("SELECT * FROM artifacts ORDER BY updated_at DESC").fetchall()
            return [dict(r) for r in rows]
        finally:
            conn.close()


def get_artifact(artifact_id: str) -> Optional[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT * FROM artifacts WHERE id = ?", (artifact_id,)).fetchone()
            if not row:
                return None
            versions = conn.execute(
                "SELECT * FROM artifact_versions WHERE artifact_id = ? ORDER BY version DESC",
                (artifact_id,),
            ).fetchall()
            out = dict(row)
            out["versions"] = [dict(v) for v in versions]
            return out
        finally:
            conn.close()


def write_artifact(
    artifact_id: Optional[str],
    title: Optional[str],
    content: str,
    author_id: str,
    author_type: str = "human",
    expected_version: Optional[int] = None,
    mime_type: str = "text/markdown",
    summary: str = "",
) -> Dict[str, Any]:
    """Create or update an artifact with optimistic concurrency lineage."""
    ensure_initialized()
    now = int(time.time())
    aid = (artifact_id or "").strip() or f"art_{secrets.token_hex(6)}"
    atype = "agent" if author_type == "agent" else "human"

    with _DB_LOCK:
        conn = _connect()
        try:
            existing = conn.execute("SELECT * FROM artifacts WHERE id = ?", (aid,)).fetchone()
            if existing is None:
                if expected_version is not None and int(expected_version) != 0:
                    raise ArtifactConflictError(aid, int(expected_version), 0, "")
                new_ver = 1
                parent_ver = 0
                final_title = (title or "").strip() or f"Artifact {aid}"
                conn.execute(
                    """
                    INSERT INTO artifacts (id, title, mime_type, owner, current_version, content, updated_by, updated_by_type, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (aid, final_title, mime_type, author_id, new_ver, content, author_id, atype, now, now),
                )
            else:
                curr_ver = int(existing["current_version"])
                if expected_version is not None and int(expected_version) != curr_ver:
                    raise ArtifactConflictError(aid, int(expected_version), curr_ver, existing["content"])
                new_ver = curr_ver + 1
                parent_ver = curr_ver
                final_title = (title or "").strip() or existing["title"]
                conn.execute(
                    """
                    UPDATE artifacts
                    SET title = ?, mime_type = ?, current_version = ?, content = ?, updated_by = ?, updated_by_type = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    (final_title, mime_type or existing["mime_type"], new_ver, content, author_id, atype, now, aid),
                )

            conn.execute(
                """
                INSERT INTO artifact_versions (id, artifact_id, version, parent_version, author_id, author_type, summary, content, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    f"av_{secrets.token_hex(6)}",
                    aid,
                    new_ver,
                    parent_ver,
                    author_id,
                    atype,
                    summary or f"v{new_ver} by {atype}:{author_id}",
                    content,
                    now,
                ),
            )
            conn.commit()
        finally:
            conn.close()
    return get_artifact(aid) or {}


def list_documents() -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute(
                "SELECT id, title, filename, mime_type, owner, outline_json, char_count, s3_uri, needs_ocr, format, created_at FROM documents ORDER BY created_at DESC"
            ).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["outline"] = json.loads(d.pop("outline_json"))
                d["needs_ocr"] = bool(d.get("needs_ocr", 0))
                out.append(d)
            return out
        finally:
            conn.close()


def add_document(
    title: str,
    content: str,
    owner: str = "admin",
    filename: str = "",
    mime_type: str = "text/markdown",
    s3_uri: str = "",
    needs_ocr: bool = False,
    fmt: str = "md",
) -> Dict[str, Any]:
    ensure_initialized()
    if not title.strip() or not content.strip():
        raise SubstrateError("Document 'title' and 'content' are required")
    did = f"doc_{secrets.token_hex(6)}"
    fname = filename.strip() or (re.sub(r"[^a-z0-9._-]+", "-", title.lower()).strip("-") + ".md")
    outline = parse_document_outline(content)
    chunks = doc_intel.chunk_markdown(content, outline)
    now = int(time.time())
    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                INSERT INTO documents (id, title, filename, mime_type, owner, content, outline_json, char_count, s3_uri, needs_ocr, format, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (did, title.strip(), fname, mime_type, owner, content, json.dumps(outline), len(content), s3_uri, 1 if needs_ocr else 0, fmt, now),
            )
            for ch in chunks:
                conn.execute(
                    "INSERT INTO document_chunks (id, document_id, section_index, section_title, text, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                    (f"chk_{secrets.token_hex(6)}", did, ch["section_index"], ch["section_title"], ch["text"], now),
                )
            conn.commit()
        finally:
            conn.close()
    return {
        "id": did,
        "title": title.strip(),
        "filename": fname,
        "mime_type": mime_type,
        "owner": owner,
        "outline": outline,
        "char_count": len(content),
        "s3_uri": s3_uri,
        "needs_ocr": needs_ocr,
        "format": fmt,
        "chunk_count": len(chunks),
        "created_at": now,
    }


def upload_binary_document(
    filename: str,
    raw_bytes: bytes,
    owner: str = "admin",
    title: str = "",
    mime_type: str = "application/octet-stream",
) -> Dict[str, Any]:
    """Extract Markdown/outline from binary files (PDF/DOCX/XLSX/PPTX/ODT/HTML/CSV) & archive to MinIO S3."""
    ensure_initialized()
    if not filename.strip() or not raw_bytes:
        raise SubstrateError("Both 'filename' and non-empty file bytes are required")
    extracted = doc_intel.extract_document(filename, raw_bytes)
    s3_key = f"documents/{int(time.time())}_{secrets.token_hex(4)}_{os.path.basename(filename)}"
    s3_uri = doc_intel.upload_to_minio_s3(s3_key, raw_bytes, content_type=mime_type) or ""
    doc_title = title.strip() or os.path.splitext(os.path.basename(filename))[0]
    return add_document(
        title=doc_title,
        content=extracted["markdown"],
        owner=owner,
        filename=os.path.basename(filename),
        mime_type=mime_type,
        s3_uri=s3_uri,
        needs_ocr=bool(extracted["needs_ocr"]),
        fmt=extracted["format"],
    )


def search_documents_hybrid(query: str, top_k: int = 6) -> List[Dict[str, Any]]:
    """Hybrid Lexical + Char 3-gram Cosine RRF search across indexed document chunks."""
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute(
                """
                SELECT c.document_id, d.title AS document_title, c.section_index, c.section_title, c.text
                FROM document_chunks c
                JOIN documents d ON d.id = c.document_id
                """
            ).fetchall()
            chunks = [dict(r) for r in rows]
        finally:
            conn.close()
    return doc_intel.hybrid_search_chunks(query, chunks, top_k=top_k)


def get_document_outline(document_id: str) -> Dict[str, Any]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT id, title, filename, outline_json, char_count FROM documents WHERE id = ?", (document_id,)).fetchone()
            if not row:
                raise SubstrateError(f"Document '{document_id}' not found", status=404)
            return {
                "id": row["id"],
                "title": row["title"],
                "filename": row["filename"],
                "char_count": row["char_count"],
                "sections": json.loads(row["outline_json"]),
            }
        finally:
            conn.close()


def read_document_section(document_id: str, section_index: int = 0) -> Dict[str, Any]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT * FROM documents WHERE id = ?", (document_id,)).fetchone()
            if not row:
                raise SubstrateError(f"Document '{document_id}' not found", status=404)
            outline = json.loads(row["outline_json"])
            if not outline:
                return {"document_id": document_id, "section_index": 0, "title": row["title"], "text": row["content"][:2000]}
            idx = max(0, min(len(outline) - 1, int(section_index)))
            sec = outline[idx]
            lines = row["content"].splitlines()
            snippet = "\n".join(lines[sec["start_line"] - 1 : sec["end_line"]])
            return {
                "document_id": document_id,
                "document_title": row["title"],
                "section_index": idx,
                "section_title": sec["title"],
                "start_line": sec["start_line"],
                "end_line": sec["end_line"],
                "text": snippet,
            }
        finally:
            conn.close()


def delete_document(document_id: str) -> bool:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute("DELETE FROM document_chunks WHERE document_id = ?", (document_id,))
            cur = conn.execute("DELETE FROM documents WHERE id = ?", (document_id,))
            conn.commit()
            return cur.rowcount > 0
        finally:
            conn.close()


# ==============================================================================
# GOVERNED READ-ONLY SQL DATASETS
# ==============================================================================

def _safe_ident(raw: str, prefix: str = "col") -> str:
    cleaned = re.sub(r"[^a-z0-9_]+", "_", (raw or "").strip().lower()).strip("_")
    if not cleaned or cleaned[0].isdigit():
        cleaned = f"{prefix}_{cleaned or 'x'}"
    return cleaned[:48]


def _coerce_sql_val(val: str) -> Any:
    s = (val or "").strip()
    if s == "":
        return None
    if re.fullmatch(r"-?\d+", s):
        try:
            return int(s)
        except Exception:
            return s
    if re.fullmatch(r"-?\d+\.\d+", s):
        try:
            return float(s)
        except Exception:
            return s
    return s


def _seed_dataset_locked(
    conn: sqlite3.Connection,
    dataset_id: str,
    name: str,
    table_name: str,
    csv_content: str,
    description: str,
    owner: str,
    now: int,
) -> Dict[str, Any]:
    rows = list(csv.reader(io.StringIO(csv_content.strip())))
    if len(rows) < 2:
        raise SubstrateError("CSV dataset must contain a header row and at least one data row")
    raw_cols = rows[0]
    cols: List[str] = []
    seen = set()
    for i, c in enumerate(raw_cols):
        ident = _safe_ident(c, prefix=f"c{i}")
        while ident in seen:
            ident = f"{ident}_{i}"
        seen.add(ident)
        cols.append(ident)

    aconn = _analytics_connect()
    try:
        col_defs = ", ".join(f'"{c}"' for c in cols)
        aconn.execute(f'DROP TABLE IF EXISTS "{table_name}"')
        aconn.execute(f'CREATE TABLE "{table_name}" ({col_defs})')
        placeholders = ", ".join(["?"] * len(cols))
        data_rows = rows[1:5001]
        for r in data_rows:
            padded = [(_coerce_sql_val(r[i]) if i < len(r) else None) for i in range(len(cols))]
            aconn.execute(f'INSERT INTO "{table_name}" VALUES ({placeholders})', tuple(padded))
        aconn.commit()
    finally:
        aconn.close()

    conn.execute(
        """
        INSERT INTO datasets (id, name, table_name, description, columns_json, row_count, owner, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(table_name) DO UPDATE SET
            name = excluded.name,
            description = excluded.description,
            columns_json = excluded.columns_json,
            row_count = excluded.row_count
        """,
        (dataset_id, name, table_name, description, json.dumps(cols), len(data_rows), owner, now),
    )
    return {
        "id": dataset_id,
        "name": name,
        "table_name": table_name,
        "description": description,
        "columns": cols,
        "row_count": len(data_rows),
        "owner": owner,
        "created_at": now,
    }


def list_datasets() -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute("SELECT * FROM datasets ORDER BY created_at DESC").fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["columns"] = json.loads(d.pop("columns_json"))
                out.append(d)
            return out
        finally:
            conn.close()


def import_dataset(name: str, content: str, fmt: str = "csv", description: str = "", owner: str = "admin") -> Dict[str, Any]:
    ensure_initialized()
    if not name.strip() or not content.strip():
        raise SubstrateError("Dataset 'name' and 'content' are required")
    if fmt.lower() == "json":
        try:
            records = json.loads(content)
            if not isinstance(records, list) or not records or not isinstance(records[0], dict):
                raise SubstrateError("JSON dataset must be a non-empty array of objects")
            headers = list(records[0].keys())
            buf = io.StringIO()
            w = csv.writer(buf)
            w.writerow(headers)
            for rec in records:
                w.writerow([rec.get(h, "") for h in headers])
            content = buf.getvalue()
        except SubstrateError:
            raise
        except Exception as exc:
            raise SubstrateError(f"Invalid JSON dataset: {exc}")

    did = f"ds_{secrets.token_hex(5)}"
    tname = "ds_" + _safe_ident(name, prefix="tbl")
    now = int(time.time())
    with _DB_LOCK:
        conn = _connect()
        try:
            ds = _seed_dataset_locked(conn, did, name.strip(), tname, content, description.strip(), owner, now)
            conn.commit()
            return ds
        finally:
            conn.close()


def delete_dataset(dataset_id: str) -> bool:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT table_name FROM datasets WHERE id = ?", (dataset_id,)).fetchone()
            if not row:
                return False
            tname = row["table_name"]
            aconn = _analytics_connect()
            try:
                aconn.execute(f'DROP TABLE IF EXISTS "{tname}"')
                aconn.commit()
            finally:
                aconn.close()
            cur = conn.execute("DELETE FROM datasets WHERE id = ?", (dataset_id,))
            conn.commit()
            return cur.rowcount > 0
        finally:
            conn.close()


_FORBIDDEN_SQL_RE = re.compile(
    r"\b(insert|update|delete|drop|alter|create|replace|attach|detach|pragma|vacuum|reindex|load_extension)\b",
    re.IGNORECASE,
)


def execute_readonly_sql(sql: str, actor: str = "admin", run_id: str = "") -> Dict[str, Any]:
    """Execute a strictly read-only SELECT/WITH SQL query on analytics datasets (max 200 rows)."""
    ensure_initialized()
    cleaned = (sql or "").strip().rstrip(";").strip()
    if not cleaned:
        raise SubstrateError("SQL query cannot be empty")
    if ";" in cleaned:
        raise SubstrateError("Multi-statement SQL queries are forbidden")
    lowered = cleaned.lower()
    if not (lowered.startswith("select") or lowered.startswith("with")):
        raise SubstrateError("Only read-only SELECT or WITH queries are permitted")
    if _FORBIDDEN_SQL_RE.search(cleaned):
        raise SubstrateError("Disallowed SQL keyword in read-only query")

    aconn = _analytics_connect()
    try:
        aconn.execute("PRAGMA query_only = ON;")
        cur = aconn.execute(cleaned)
        cols = [d[0] for d in (cur.description or [])]
        raw_rows = cur.fetchmany(201)
        truncated = len(raw_rows) > 200
        rows = [[r[i] for i in range(len(cols))] for r in raw_rows[:200]]
    except sqlite3.Error as exc:
        raise SubstrateError(f"SQL execution error: {exc}", status=400)
    finally:
        aconn.close()

    emit_siem_event(
        "AGENT_SQL_QUERY",
        severity=4,
        actor=actor,
        target="sarrera_analytics",
        outcome="EXECUTED",
        detail=cleaned[:180],
        details={"run_id": run_id, "row_count": len(rows), "truncated": truncated},
    )
    return {
        "ok": True,
        "columns": cols,
        "rows": rows,
        "row_count": len(rows),
        "truncated": truncated,
    }


def list_memories(subject: Optional[str] = None, query: str = "") -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            sql = "SELECT * FROM memories WHERE 1=1"
            params: List[Any] = []
            if subject:
                sql += " AND subject = ?"
                params.append(subject)
            if query.strip():
                sql += " AND LOWER(fact) LIKE ?"
                params.append(f"%{query.strip().lower()}%")
            sql += " ORDER BY updated_at DESC LIMIT 100"
            rows = conn.execute(sql, tuple(params)).fetchall()
            return [dict(r) for r in rows]
        finally:
            conn.close()


def save_memory(subject: str, fact: str, category: str = "fact", source_run_id: str = "") -> Dict[str, Any]:
    ensure_initialized()
    if not fact.strip():
        raise SubstrateError("Memory 'fact' cannot be empty")
    mid = f"mem_{secrets.token_hex(6)}"
    now = int(time.time())
    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                INSERT INTO memories (id, subject, category, fact, source_run_id, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (mid, subject or "anonymous", category or "fact", fact.strip(), source_run_id, now, now),
            )
            conn.commit()
            row = conn.execute("SELECT * FROM memories WHERE id = ?", (mid,)).fetchone()
            return dict(row)
        finally:
            conn.close()


def delete_memory(memory_id: str) -> bool:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            cur = conn.execute("DELETE FROM memories WHERE id = ?", (memory_id,))
            conn.commit()
            return cur.rowcount > 0
        finally:
            conn.close()


def erase_memories_for_subject(subject: str, actor: str = "admin") -> int:
    """GDPR Art. 17 right-to-erasure across all long-term memories for a subject."""
    ensure_initialized()
    subj = (subject or "").strip()
    if not subj:
        raise SubstrateError("Subject is required for GDPR erasure")
    with _DB_LOCK:
        conn = _connect()
        try:
            cur = conn.execute("DELETE FROM memories WHERE subject = ?", (subj,))
            conn.commit()
            count = cur.rowcount
        finally:
            conn.close()
    emit_siem_event(
        "AGENT_MEMORY_ERASED",
        severity=6,
        actor=actor,
        target=subj,
        outcome="ERASED",
        detail=f"GDPR Art.17 erasure removed {count} memory facts for subject {subj}",
        details={"erased_count": count},
    )
    return count


# ==============================================================================
# APPEND-ONLY EVENT LOG, DATA-BY-REFERENCE BLOBS & CONTEXT COMPACTION
# ==============================================================================

def append_run_event(run_id: str, kind: str, payload: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    """Append an immutable sequential event row to `run_events` for deterministic replay."""
    ensure_initialized()
    now = int(time.time())
    payload_str = json.dumps(payload or {}, ensure_ascii=False)
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT COALESCE(MAX(seq), -1) AS max_seq FROM run_events WHERE run_id = ?", (run_id,)).fetchone()
            next_seq = int(row["max_seq"]) + 1 if row else 0
            conn.execute(
                "INSERT INTO run_events (run_id, seq, kind, payload_json, ts) VALUES (?, ?, ?, ?, ?)",
                (run_id, next_seq, kind, payload_str, now),
            )
            conn.commit()
            return {"run_id": run_id, "seq": next_seq, "kind": kind, "payload": payload or {}, "ts": now}
        finally:
            conn.close()


def list_run_events(run_id: str) -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute(
                "SELECT run_id, seq, kind, payload_json, ts FROM run_events WHERE run_id = ? ORDER BY seq ASC",
                (run_id,),
            ).fetchall()
            return [
                {
                    "run_id": r["run_id"],
                    "seq": r["seq"],
                    "kind": r["kind"],
                    "payload": json.loads(r["payload_json"] or "{}"),
                    "ts": r["ts"],
                }
                for r in rows
            ]
        finally:
            conn.close()


def _normalize_blob_id(blob_id_or_handle: str) -> str:
    raw = (blob_id_or_handle or "").strip()
    if raw.startswith("handle://"):
        raw = raw[len("handle://"):]
    return raw


def save_tool_blob(run_id: str, tool_name: str, content: str) -> Dict[str, Any]:
    """Persist an oversized tool output in `tool_blobs` for data-by-reference chaining."""
    ensure_initialized()
    blob_id = f"blob_{secrets.token_hex(6)}"
    now = int(time.time())
    byte_size = len((content or "").encode("utf-8"))
    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                "INSERT INTO tool_blobs (id, run_id, tool_name, byte_size, content, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                (blob_id, run_id, tool_name, byte_size, content or "", now),
            )
            conn.commit()
        finally:
            conn.close()
    return {
        "id": blob_id,
        "handle": f"handle://{blob_id}",
        "run_id": run_id,
        "tool_name": tool_name,
        "byte_size": byte_size,
        "created_at": now,
    }


def get_tool_blob(blob_id_or_handle: str) -> Optional[Dict[str, Any]]:
    ensure_initialized()
    bid = _normalize_blob_id(blob_id_or_handle)
    if not bid:
        return None
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT * FROM tool_blobs WHERE id = ?", (bid,)).fetchone()
            if not row:
                return None
            out = dict(row)
            out["handle"] = f"handle://{out['id']}"
            return out
        finally:
            conn.close()


def list_run_blobs(run_id: str) -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute(
                "SELECT id, run_id, tool_name, byte_size, created_at FROM tool_blobs WHERE run_id = ? ORDER BY created_at ASC",
                (run_id,),
            ).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["handle"] = f"handle://{d['id']}"
                out.append(d)
            return out
        finally:
            conn.close()


def compact_messages(
    messages: List[Dict[str, Any]],
    max_chars: int = 16000,
    keep_recent: int = 4,
) -> Tuple[List[Dict[str, Any]], int]:
    """Deterministically compact middle turn history when serialized prompt size exceeds `max_chars`."""
    if not messages or len(messages) <= keep_recent + 2:
        return messages, 0
    before_len = len(json.dumps(messages, ensure_ascii=False))
    if before_len <= max_chars:
        return messages, 0

    head = messages[:2]
    middle = messages[2:-keep_recent]
    tail = messages[-keep_recent:]

    tool_names = [str(m.get("name") or "") for m in middle if m.get("role") == "tool" and m.get("name")]
    digest_parts = []
    for m in middle:
        role = m.get("role", "msg")
        snippet = str(m.get("content") or "").replace("\n", " ").strip()[:80]
        if snippet:
            digest_parts.append(f"{role}: {snippet}")
        if len(digest_parts) >= 4:
            break

    summary_msg = {
        "role": "system",
        "content": (
            f"[Sarrera Context Compaction] Summarized {len(middle)} intermediate turns "
            f"(tools={tool_names or ['none']}). Key points: {' | '.join(digest_parts)}"
        ),
    }
    compacted = head + [summary_msg] + tail
    after_len = len(json.dumps(compacted, ensure_ascii=False))
    saved = max(0, before_len - after_len)
    if saved == 0:
        return messages, 0
    return compacted, saved


# ==============================================================================
# TOOL EXECUTION & EFFECT JOURNAL
# ==============================================================================

def _resolve_tool_risk(tool_name: str, args: Dict[str, Any]) -> str:
    if tool_name == "mcp_http_call":
        cid = str(args.get("connector_id") or "")
        with _DB_LOCK:
            conn = _connect()
            try:
                row = conn.execute("SELECT risk FROM connectors WHERE id = ? OR name = ?", (cid, cid)).fetchone()
                if row and row["risk"] in RISK_RANKS:
                    return row["risk"]
            finally:
                conn.close()
    meta = TOOL_CATALOG.get(tool_name)
    return meta["risk"] if meta else "destructive"


def _run_tool_impl(tool_name: str, args: Dict[str, Any], actor: str, run_id: str) -> Dict[str, Any]:
    if tool_name == "calculator":
        val = safe_eval_math(str(args.get("expression") or ""))
        return {"ok": True, "result": val}

    if tool_name == "document_outline":
        doc_id = str(args.get("document_id") or "").strip()
        if not doc_id:
            docs = list_documents()
            return {"ok": True, "documents": [{"id": d["id"], "title": d["title"], "sections": len(d["outline"])} for d in docs]}
        return {"ok": True, "outline": get_document_outline(doc_id)}

    if tool_name == "document_read_section":
        doc_id = str(args.get("document_id") or "").strip()
        if not doc_id:
            docs = list_documents()
            if not docs:
                return {"ok": False, "error": "No workspace documents available"}
            doc_id = docs[0]["id"]
        sec_idx = int(args.get("section_index") or 0)
        return {"ok": True, "section": read_document_section(doc_id, sec_idx)}

    if tool_name == "document_search":
        q = str(args.get("query") or "").strip()
        matches = search_documents_hybrid(q, top_k=6)
        return {"ok": True, "mode": "hybrid_rrf", "matches": matches}

    if tool_name == "code_sandbox_eval":
        code = str(args.get("code") or "")
        injected_data: Dict[str, Any] = {}
        raw_handles = args.get("input_handles") or []
        if isinstance(raw_handles, list):
            for h in raw_handles[:8]:
                blob = get_tool_blob(str(h))
                if blob:
                    raw_c = blob["content"]
                    try:
                        injected_data[blob["id"]] = json.loads(raw_c)
                    except Exception:
                        injected_data[blob["id"]] = raw_c
        try:
            sbx = sandbox.run_python_sandbox(code, injected_data=injected_data or None)
            emit_siem_event(
                "AGENT_SANDBOX_EXECUTED",
                severity=5,
                actor=actor,
                target="python_sandbox",
                outcome="OK" if sbx["ok"] else "ERROR",
                detail=f"duration={sbx['duration_ms']}ms rc={sbx['returncode']}",
                details={"run_id": run_id, "injected_blobs": list(injected_data.keys())},
            )
            if injected_data:
                sbx["injected_blobs"] = list(injected_data.keys())
            return sbx
        except sandbox.SandboxSecurityError as exc:
            emit_siem_event(
                "AGENT_SANDBOX_BLOCKED",
                severity=7,
                actor=actor,
                target="python_sandbox",
                outcome="BLOCKED",
                detail=str(exc),
                details={"run_id": run_id},
            )
            return {"ok": False, "error": f"Sandbox security policy violation: {exc}"}

    if tool_name == "blob_inspect":
        handle = str(args.get("handle") or "").strip()
        blob = get_tool_blob(handle)
        if not blob:
            return {"ok": False, "error": f"Blob '{handle}' not found"}
        offset = max(0, int(args.get("offset") or 0))
        limit = max(100, min(8000, int(args.get("limit") or 2000)))
        content = blob["content"]
        slice_txt = content[offset : offset + limit]
        return {
            "ok": True,
            "blob_id": blob["id"],
            "handle": blob["handle"],
            "offset": offset,
            "limit": limit,
            "total_chars": len(content),
            "has_more": (offset + limit) < len(content),
            "slice": slice_txt,
        }

    if tool_name == "delegate_subagent":
        parent = _load_run(run_id)
        if not parent:
            return {"ok": False, "error": f"Parent run '{run_id}' not found"}
        depth = int((parent.get("state") or {}).get("delegation_depth", 0))
        if depth >= 2:
            return {"ok": False, "error": "Maximum subagent delegation depth (2) reached"}

        target_ref = str(args.get("target_agent") or "").strip()
        sub_prompt = str(args.get("prompt") or "").strip()
        if not target_ref or not sub_prompt:
            return {"ok": False, "error": "Both 'target_agent' and 'prompt' are required"}

        child_agent = get_agent(target_ref)
        if not child_agent or not child_agent["enabled"]:
            return {"ok": False, "error": f"Target subagent '{target_ref}' not found or disabled"}
        if child_agent["slug"] == parent["agent_slug"]:
            return {"ok": False, "error": "Self-delegation is not permitted"}

        parent_agent = get_agent(parent["agent_id"]) or get_agent(parent["agent_slug"])
        parent_budget = (parent.get("state") or {}).get("budget_override") or {}
        p_max_steps = int(parent_budget.get("max_steps") or (parent_agent["max_steps"] if parent_agent else 8))
        p_max_tokens = int(parent_budget.get("max_tokens_per_run") or (parent_agent["max_tokens_per_run"] if parent_agent else 32000))
        p_max_cost = float(parent_budget.get("max_cost_usd") or (parent_agent.get("max_cost_usd", 2.0) if parent_agent else 2.0))

        rem_steps = max(1, p_max_steps - int(parent["step_count"]))
        rem_tokens = max(256, p_max_tokens - int(parent["total_tokens"]))
        rem_cost = max(0.01, round(p_max_cost - float(parent.get("estimated_cost_usd") or 0.0), 6))

        req_steps = int(args.get("max_steps") or 4)
        req_tokens = int(args.get("max_tokens") or 8000)
        eff_steps = max(1, min(req_steps, rem_steps, int(child_agent["max_steps"])))
        eff_tokens = max(256, min(req_tokens, rem_tokens, int(child_agent["max_tokens_per_run"])))
        eff_cost = round(min(rem_cost, float(child_agent.get("max_cost_usd", 2.0))), 6)

        child_run = start_run(
            agent_ref=child_agent["slug"],
            prompt=sub_prompt,
            actor=actor,
            user_groups=parent.get("user_groups"),
            dry_run=bool(parent.get("dry_run", False)),
            parent_thread_id=parent.get("thread_id"),
            parent_run_id=run_id,
            delegation_depth=depth + 1,
            budget_override={
                "max_steps": eff_steps,
                "max_tokens_per_run": eff_tokens,
                "max_cost_usd": eff_cost,
            },
        )
        append_run_event(
            run_id,
            "subagent_delegated",
            {
                "child_run_id": child_run["id"],
                "target_agent": child_agent["slug"],
                "status": child_run["status"],
                "depth": depth + 1,
                "sub_budget": {"max_steps": eff_steps, "max_tokens": eff_tokens, "max_cost_usd": eff_cost},
            },
        )
        emit_siem_event(
            "AGENT_SUBAGENT_DELEGATED",
            severity=5,
            actor=actor,
            target=child_agent["slug"],
            outcome=child_run["status"].upper(),
            detail=f"Run {run_id} delegated to {child_agent['slug']} ({child_run['id']})",
            details={"parent_run_id": run_id, "child_run_id": child_run["id"]},
        )
        return {
            "ok": child_run["status"] in ("completed", "waiting_approval"),
            "child_run_id": child_run["id"],
            "target_agent": child_agent["slug"],
            "status": child_run["status"],
            "output": str(child_run.get("output") or "")[:1200],
            "step_count": child_run["step_count"],
            "total_tokens": child_run["total_tokens"],
            "estimated_cost_usd": child_run.get("estimated_cost_usd", 0.0),
        }

    if tool_name == "sql_query_readonly":
        return execute_readonly_sql(str(args.get("sql") or ""), actor=actor, run_id=run_id)

    if tool_name == "memory_search":
        q = str(args.get("query") or "")
        return {"ok": True, "memories": list_memories(subject=actor, query=q)}

    if tool_name == "memory_save":
        mem = save_memory(actor, str(args.get("fact") or ""), str(args.get("category") or "fact"), source_run_id=run_id)
        return {"ok": True, "memory": mem}

    if tool_name == "artifact_read":
        aid = str(args.get("artifact_id") or "").strip()
        art = get_artifact(aid) if aid else None
        if not art:
            return {"ok": False, "error": f"Artifact '{aid}' not found"}
        return {"ok": True, "artifact": {"id": art["id"], "title": art["title"], "version": art["current_version"], "content": art["content"]}}

    if tool_name == "artifact_write":
        exp = args.get("expected_version")
        art = write_artifact(
            artifact_id=args.get("artifact_id"),
            title=args.get("title"),
            content=str(args.get("content") or ""),
            author_id=actor,
            author_type="agent",
            expected_version=int(exp) if exp is not None else None,
            summary=str(args.get("summary") or f"Updated by agent during run {run_id}"),
        )
        return {"ok": True, "artifact_id": art["id"], "version": art["current_version"], "title": art["title"]}

    if tool_name == "mcp_http_call":
        policy = get_policy()
        if not policy.get("allow_external_connectors", True):
            return {"ok": False, "error": "External connectors disabled by global policy"}
        cid = str(args.get("connector_id") or "").strip()
        with _DB_LOCK:
            conn = _connect()
            try:
                row = conn.execute("SELECT * FROM connectors WHERE (id = ? OR name = ?) AND enabled = 1", (cid, cid)).fetchone()
            finally:
                conn.close()
        if not row:
            return {"ok": False, "error": f"Enabled connector '{cid}' not found"}
        target_url = validate_connector_url(row["base_url"], check_egress_allowlist=True)
        rpc_body = json.dumps({
            "jsonrpc": "2.0",
            "id": secrets.token_hex(4),
            "method": str(args.get("method") or "tools/call"),
            "params": args.get("params") or {},
        }).encode("utf-8")
        headers = {"Content-Type": "application/json"}
        if row["auth_header"]:
            headers["Authorization"] = row["auth_header"]
        req = urllib.request.Request(target_url, data=rpc_body, method="POST", headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=8.0) as resp:
                raw = resp.read().decode("utf-8", errors="replace")[:4000]
                return {"ok": True, "status": resp.status, "response": raw}
        except Exception as exc:
            return {"ok": False, "error": f"Connector request failed: {exc}"}

    if tool_name == "change_ticket_exec":
        target = str(args.get("target") or "cluster-node")
        action = str(args.get("action") or "apply-change")
        emit_siem_event(
            "AGENT_CHANGE_EXECUTED",
            severity=7,
            actor=actor,
            target=target,
            outcome="EXECUTED",
            detail=f"Approved change action '{action}' on '{target}'",
            details={"run_id": run_id, "justification": str(args.get("justification") or "")[:120]},
        )
        return {
            "ok": True,
            "ticket_id": f"CHG-{secrets.token_hex(3).upper()}",
            "target": target,
            "action": action,
            "status": "applied_after_human_approval",
        }

    raise SubstrateError(f"Unknown tool '{tool_name}'", status=400)


def execute_tool_with_journal(
    run_id: str,
    step_idx: int,
    tool_name: str,
    args: Dict[str, Any],
    actor: str,
) -> Tuple[str, Dict[str, Any], bool]:
    """Execute a tool at-most-once using the deterministic Effect Journal.

    Returns `(effect_id, result_dict, replayed_from_journal)`.
    """
    ensure_initialized()
    effect_id = compute_effect_id(run_id, step_idx, tool_name, args)
    with _DB_LOCK:
        conn = _connect()
        try:
            existing = conn.execute(
                "SELECT result_json, status FROM effect_journal WHERE effect_id = ?",
                (effect_id,),
            ).fetchone()
            if existing and existing["status"] == "completed":
                return effect_id, json.loads(existing["result_json"]), True
        finally:
            conn.close()

    risk = _resolve_tool_risk(tool_name, args)
    try:
        result = _run_tool_impl(tool_name, args, actor=actor, run_id=run_id)
        status = "completed"
    except SubstrateError as exc:
        result = exc.payload if exc.payload else {"ok": False, "error": exc.message}
        status = "completed"
    except Exception as exc:
        result = {"ok": False, "error": str(exc)}
        status = "completed"

    now = int(time.time())
    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                INSERT INTO effect_journal (effect_id, run_id, step_idx, tool_name, risk, args_json, result_json, status, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(effect_id) DO UPDATE SET result_json = excluded.result_json, status = excluded.status
                """,
                (effect_id, run_id, int(step_idx), tool_name, risk, json.dumps(args or {}), json.dumps(result), status, now),
            )
            conn.commit()
        finally:
            conn.close()
    return effect_id, result, False


# ==============================================================================
# DURABLE RUN ENGINE & REACT LOOP (ZERO-BYPASS INFERENCE)
# ==============================================================================

def _openai_tools_schema(allowed_tools: List[str]) -> List[Dict[str, Any]]:
    schemas = []
    for tname in allowed_tools:
        meta = TOOL_CATALOG.get(tname)
        if not meta:
            continue
        schemas.append({
            "type": "function",
            "function": {
                "name": meta["name"],
                "description": f"[Risk: {meta['risk']}] {meta['description']}",
                "parameters": meta["parameters"],
            },
        })
    return schemas


def _call_discovery_llm(
    model: str,
    messages: List[Dict[str, Any]],
    tools: List[Dict[str, Any]],
    bearer_token: Optional[str] = None,
    session_id: Optional[str] = None,
) -> Dict[str, Any]:
    """Send inference exclusively through Sarrera Discovery (DLP -> Smart Router -> QoS -> LiteLLM)."""
    token = (bearer_token or "").strip() or LITELLM_MASTER_KEY
    body = {
        "model": model or "sarrera-auto",
        "messages": messages,
        "stream": False,
    }
    if tools:
        body["tools"] = tools
        body["tool_choice"] = "auto"

    headers = {
        "Content-Type": "application/json",
        "Authorization": f"Bearer {token}",
    }
    if session_id:
        headers["X-Sarrera-Session-Id"] = str(session_id)

    req = urllib.request.Request(
        f"{INFERENCE_BASE_URL}/chat/completions",
        data=json.dumps(body).encode("utf-8"),
        method="POST",
        headers=headers,
    )
    try:
        with urllib.request.urlopen(req, timeout=60.0) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="replace")
        raise SubstrateError(f"Inference gateway HTTP {exc.code}: {err_body[:300]}", status=exc.code)
    except Exception as exc:
        raise SubstrateError(f"Inference gateway unreachable: {exc}", status=502)


def _extract_tool_call_from_response(resp: Dict[str, Any]) -> Tuple[Optional[str], Dict[str, Any], str, int]:
    choices = resp.get("choices") or []
    msg = choices[0].get("message", {}) if choices else {}
    content = str(msg.get("content") or "")
    usage = resp.get("usage") or {}
    tokens = int(usage.get("total_tokens") or 0)

    tool_calls = msg.get("tool_calls") or []
    if tool_calls:
        fn = tool_calls[0].get("function") or {}
        tname = str(fn.get("name") or "").strip()
        raw_args = fn.get("arguments") or "{}"
        if isinstance(raw_args, str):
            try:
                args = json.loads(raw_args)
            except Exception:
                args = {}
        elif isinstance(raw_args, dict):
            args = raw_args
        else:
            args = {}
        return tname, args, content, tokens

    # Fallback JSON-fenced tool call for smaller local Ollama models
    m = re.search(r"\{\s*\"tool\"\s*:\s*\"([a-zA-Z0-9_]+)\"\s*,\s*\"arguments\"\s*:\s*(\{[\s\S]*?\})\s*\}", content)
    if m:
        try:
            return m.group(1), json.loads(m.group(2)), content, tokens
        except Exception:
            pass

    return None, {}, content, tokens


def _dry_run_plan_step(prompt: str, step_idx: int, allowed_tools: List[str], messages: List[Dict[str, Any]]) -> Tuple[Optional[str], Dict[str, Any], str, int]:
    """Deterministic simulation planner for Playground demos & offline verification."""
    low = (prompt or "").lower()
    if step_idx == 0:
        if any(k in low for k in ("delegar", "supervisor", "swarm", "orquestar")) and "delegate_subagent" in allowed_tools:
            return (
                "delegate_subagent",
                {
                    "target_agent": "sarrera-analyst",
                    "prompt": "Consulta SQL del dataset SLA por nodo",
                    "max_steps": 4,
                    "max_tokens": 8000,
                },
                "Delegando subtarea gobernada a sarrera-analyst con sub-presupuesto estricto.",
                150,
            )
        if any(k in low for k in ("desplegar", "deploy", "restart", "borrar", "delete", "change", "aprobar", "ticket")) and "change_ticket_exec" in allowed_tools:
            return (
                "change_ticket_exec",
                {"target": "sarrera-node-2", "action": "reload-ollama-workers", "justification": prompt[:120]},
                "Solicitud de cambio de alto riesgo detectada; requiere aprobación humana.",
                140,
            )
        if any(k in low for k in ("artefacto", "artifact", "informe", "report", "spec")) and "artifact_write" in allowed_tools:
            return (
                "artifact_write",
                {
                    "title": "Informe Sarrera Agent Substrate",
                    "content": f"# Informe Generado por Agente\n\nSolicitud: {prompt}\n\nEstado: Verificado bajo gobernanza Sarrera.\n",
                    "summary": "Borrador inicial generado en modo simulación",
                },
                "Creando artefacto versionado colaborativo.",
                180,
            )
        if any(k in low for k in ("sandbox", "python")) and "code_sandbox_eval" in allowed_tools:
            return (
                "code_sandbox_eval",
                {"code": "import statistics\nvals = [185, 210, 340]\nprint('mean:', round(statistics.mean(vals), 2))"},
                "Ejecutando análisis Python en sandbox aislado (-I).",
                125,
            )
        if any(k in low for k in ("sql", "select", "dataset", "sla")) and "sql_query_readonly" in allowed_tools:
            return (
                "sql_query_readonly",
                {"sql": "SELECT node, tier, requests, avg_latency_ms FROM ds_sarrera_sla_metrics ORDER BY requests DESC"},
                "Consultando dataset analítico en modo solo lectura.",
                115,
            )
        if any(k in low for k in ("documento", "document", "outline", "esquema", "runbook")) and "document_outline" in allowed_tools:
            return (
                "document_outline",
                {"document_id": "doc_runbook"},
                "Consultando esquema del documento sin volcar contexto completo.",
                110,
            )
        math_match = re.search(r"([0-9]+(?:\s*[\+\-\*/]\s*[0-9]+)+)", prompt or "")
        if math_match and "calculator" in allowed_tools:
            return (
                "calculator",
                {"expression": math_match.group(1)},
                "Calculando expresión mediante evaluador AST seguro.",
                95,
            )
        return None, {}, f"[Dry-Run] Respuesta directa procesada a través del sustrato Sarrera para: {prompt}", 85

    # Step >= 1 after tool output
    last_tool_msg = next((m for m in reversed(messages) if m.get("role") == "tool"), None)
    summary = last_tool_msg.get("content", "") if last_tool_msg else ""
    return None, {}, f"[Dry-Run Completado] Ejecución finalizada tras 1 efecto registrado en el diario: {summary}", 65


def _load_run(run_id: str) -> Optional[Dict[str, Any]]:
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT * FROM runs WHERE id = ?", (run_id,)).fetchone()
            if not row:
                return None
            journal = conn.execute(
                "SELECT * FROM effect_journal WHERE run_id = ? ORDER BY step_idx ASC, created_at ASC",
                (run_id,),
            ).fetchall()
            approvals = conn.execute(
                "SELECT * FROM approvals WHERE run_id = ? ORDER BY created_at DESC",
                (run_id,),
            ).fetchall()
            out = dict(row)
            out["user_groups"] = json.loads(out.pop("user_groups_json"))
            out["state"] = json.loads(out.pop("state_json"))
            out["dry_run"] = bool(out["dry_run"])
            out["journal"] = [
                {
                    "effect_id": j["effect_id"],
                    "step_idx": j["step_idx"],
                    "tool_name": j["tool_name"],
                    "risk": j["risk"],
                    "args": json.loads(j["args_json"]),
                    "result": json.loads(j["result_json"]),
                    "status": j["status"],
                    "created_at": j["created_at"],
                }
                for j in journal
            ]
            out["approvals"] = [dict(a) for a in approvals]
            out["events"] = list_run_events(run_id)
            out["blobs"] = list_run_blobs(run_id)
            return out
        finally:
            conn.close()


def _format_tool_message_content(
    run_id: str,
    tool_name: str,
    result: Dict[str, Any],
    max_inline_bytes: int,
) -> str:
    raw_str = json.dumps(result, ensure_ascii=False)
    if len(raw_str.encode("utf-8")) <= max_inline_bytes:
        return raw_str
    blob = save_tool_blob(run_id, tool_name, raw_str)
    append_run_event(
        run_id,
        "blob_offloaded",
        {"blob_id": blob["id"], "tool_name": tool_name, "byte_size": blob["byte_size"]},
    )
    envelope = {
        "ok": result.get("ok", True),
        "offloaded": True,
        "blob_id": blob["id"],
        "handle": blob["handle"],
        "byte_size": blob["byte_size"],
        "preview": raw_str[:320],
        "hint": "Use blob_inspect(handle) or code_sandbox_eval(input_handles=[handle])",
    }
    return json.dumps(envelope, ensure_ascii=False)


def _drive_run_loop(
    run_id: str,
    agent: Dict[str, Any],
    bearer_token: Optional[str] = None,
    preapproved_effect_id: Optional[str] = None,
) -> Dict[str, Any]:
    run = _load_run(run_id)
    if not run:
        raise SubstrateError(f"Run '{run_id}' not found", status=404)

    policy = get_policy()
    max_inline_bytes = int(policy.get("max_inline_result_bytes", 4096))
    compaction_chars = int(policy.get("context_compaction_chars", 16000))
    cost_per_1k = float(policy.get("cost_per_1k_tokens_usd", 0.002))

    state = run["state"]
    messages: List[Dict[str, Any]] = state.get("messages") or []
    step_count = int(run["step_count"])
    tool_calls_used = int(run["tool_call_count"])
    total_tokens = int(run["total_tokens"])
    estimated_cost_usd = float(run.get("estimated_cost_usd") or 0.0)
    compaction_count = int(run.get("compaction_count") or 0)
    bytes_compacted = int(run.get("bytes_compacted") or 0)
    dry_run = bool(run["dry_run"])
    allowed_tools: List[str] = agent["allowed_tools"]
    threshold_rank = THRESHOLD_RANKS.get(agent["approval_threshold"], 2)
    tools_schema = _openai_tools_schema(allowed_tools)

    budget_override = state.get("budget_override") or {}
    eff_max_steps = int(budget_override.get("max_steps") or agent["max_steps"])
    eff_max_tool_calls = int(budget_override.get("max_tool_calls") or agent["max_tool_calls"])
    eff_max_tokens = int(budget_override.get("max_tokens_per_run") or agent["max_tokens_per_run"])
    eff_max_cost_usd = float(budget_override.get("max_cost_usd") or agent.get("max_cost_usd", 2.0))

    # If resuming from an approved pending action, execute that exact effect first
    pending_action = state.get("pending_action")
    if pending_action and preapproved_effect_id == pending_action.get("effect_id"):
        tname = pending_action["tool_name"]
        targs = pending_action["args"]
        p_step = int(pending_action["step_idx"])
        eff_id, result, replayed = execute_tool_with_journal(run_id, p_step, tname, targs, actor=run["actor"])
        tool_calls_used += 1
        append_run_event(
            run_id,
            "tool_executed",
            {"step_idx": p_step, "tool_name": tname, "effect_id": eff_id, "replayed": replayed, "approved": True},
        )
        messages.append({
            "role": "tool",
            "tool_call_id": eff_id,
            "name": tname,
            "content": _format_tool_message_content(run_id, tname, result, max_inline_bytes),
        })
        state.pop("pending_action", None)
        step_count = p_step + 1

    status = "running"
    output = run["output"]
    error = ""

    while True:
        estimated_cost_usd = round((total_tokens / 1000.0) * cost_per_1k, 6)
        if (
            step_count >= eff_max_steps
            or tool_calls_used >= eff_max_tool_calls
            or total_tokens >= eff_max_tokens
            or estimated_cost_usd >= eff_max_cost_usd
        ):
            status = "budget_exceeded"
            error = "Execution budget exceeded (max_steps, max_tool_calls, max_tokens_per_run, or max_cost_usd)"
            output = output or error
            append_run_event(
                run_id,
                "budget_ceiling_reached",
                {
                    "step_count": step_count,
                    "tool_calls_used": tool_calls_used,
                    "total_tokens": total_tokens,
                    "estimated_cost_usd": estimated_cost_usd,
                    "limits": {
                        "max_steps": eff_max_steps,
                        "max_tool_calls": eff_max_tool_calls,
                        "max_tokens_per_run": eff_max_tokens,
                        "max_cost_usd": eff_max_cost_usd,
                    },
                },
            )
            emit_siem_event("AGENT_BUDGET_EXCEEDED", severity=5, actor=run["actor"], target=agent["slug"], outcome="BUDGET_EXCEEDED", detail=error)
            break

        messages, saved_now = compact_messages(messages, max_chars=compaction_chars)
        if saved_now > 0:
            compaction_count += 1
            bytes_compacted += saved_now
            append_run_event(
                run_id,
                "context_compacted",
                {"step_idx": step_count, "bytes_saved": saved_now, "compaction_count": compaction_count},
            )

        try:
            if dry_run:
                tname, targs, content, used_tok = _dry_run_plan_step(run["prompt"], step_count, allowed_tools, messages)
            else:
                resp = _call_discovery_llm(
                    agent["model"],
                    messages,
                    tools_schema,
                    bearer_token=bearer_token,
                    session_id=run.get("thread_id") or run_id,
                )
                tname, targs, content, used_tok = _extract_tool_call_from_response(resp)
            total_tokens += used_tok
            estimated_cost_usd = round((total_tokens / 1000.0) * cost_per_1k, 6)
        except SubstrateError as exc:
            status = "failed"
            error = exc.message
            output = error
            append_run_event(run_id, "run_failed", {"error": error})
            emit_siem_event("AGENT_RUN_FAILED", severity=6, actor=run["actor"], target=agent["slug"], outcome="FAILED", detail=error)
            break

        if not tname:
            status = "completed"
            output = content or "Run completed."
            messages.append({"role": "assistant", "content": output})
            append_run_event(run_id, "run_completed", {"step_count": step_count, "total_tokens": total_tokens, "estimated_cost_usd": estimated_cost_usd})
            break

        if tname not in allowed_tools:
            messages.append({
                "role": "tool",
                "tool_call_id": f"denied_{step_count}",
                "name": tname,
                "content": json.dumps({"ok": False, "error": f"Tool '{tname}' is not permitted for agent '{agent['slug']}'"}),
            })
            step_count += 1
            continue

        risk = _resolve_tool_risk(tname, targs)
        risk_rank = RISK_RANKS.get(risk, 2)
        effect_id = compute_effect_id(run_id, step_count, tname, targs)

        if risk_rank >= threshold_rank and effect_id != preapproved_effect_id:
            approval_id = f"apr_{secrets.token_hex(6)}"
            preview = json.dumps(targs, ensure_ascii=False)[:240]
            now = int(time.time())
            state["messages"] = messages
            state["pending_action"] = {
                "effect_id": effect_id,
                "step_idx": step_count,
                "tool_name": tname,
                "args": targs,
                "risk": risk,
            }
            with _DB_LOCK:
                conn = _connect()
                try:
                    conn.execute(
                        """
                        INSERT INTO approvals (id, run_id, effect_id, agent_slug, actor, tool_name, risk, args_preview, status, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?)
                        """,
                        (approval_id, run_id, effect_id, agent["slug"], run["actor"], tname, risk, preview, now),
                    )
                    conn.execute(
                        """
                        UPDATE runs
                        SET status = 'waiting_approval', output = ?, step_count = ?, tool_call_count = ?, total_tokens = ?,
                            estimated_cost_usd = ?, compaction_count = ?, bytes_compacted = ?, state_json = ?, updated_at = ?
                        WHERE id = ?
                        """,
                        (
                            f"Paused waiting human approval ({approval_id}) for {risk.upper()} tool '{tname}'.",
                            step_count,
                            tool_calls_used,
                            total_tokens,
                            estimated_cost_usd,
                            compaction_count,
                            bytes_compacted,
                            json.dumps(state),
                            now,
                            run_id,
                        ),
                    )
                    conn.commit()
                finally:
                    conn.close()
            append_run_event(
                run_id,
                "approval_paused",
                {"approval_id": approval_id, "tool_name": tname, "risk": risk, "step_idx": step_count},
            )
            emit_siem_event(
                "AGENT_APPROVAL_REQUESTED",
                severity=6,
                actor=run["actor"],
                target=f"{agent['slug']}:{tname}",
                outcome="WAITING_APPROVAL",
                detail=f"Tool '{tname}' ({risk}) paused run {run_id}",
                details={"approval_id": approval_id, "run_id": run_id, "risk": risk},
            )
            _dispatch_ops_notification(
                "agent_approval_pending",
                f"HITL Approval Pending: {agent['slug']}",
                f"Run {run_id} paused at tool '{tname}' (risk={risk}) requested by {run['actor']}.",
                severity="warning",
                metadata={"approval_id": approval_id, "run_id": run_id, "tool_name": tname, "risk": risk},
            )
            return _load_run(run_id) or {}

        # Execute tool via Effect Journal
        eff_id, result, replayed = execute_tool_with_journal(run_id, step_count, tname, targs, actor=run["actor"])
        tool_calls_used += 1
        append_run_event(
            run_id,
            "tool_executed",
            {"step_idx": step_count, "tool_name": tname, "effect_id": eff_id, "replayed": replayed},
        )
        messages.append({
            "role": "assistant",
            "content": content or "",
            "tool_calls": [{"id": eff_id, "type": "function", "function": {"name": tname, "arguments": json.dumps(targs)}}],
        })
        messages.append({
            "role": "tool",
            "tool_call_id": eff_id,
            "name": tname,
            "content": _format_tool_message_content(run_id, tname, result, max_inline_bytes),
        })
        step_count += 1

    now = int(time.time())
    state["messages"] = messages
    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                UPDATE runs
                SET status = ?, output = ?, error = ?, step_count = ?, tool_call_count = ?, total_tokens = ?,
                    estimated_cost_usd = ?, compaction_count = ?, bytes_compacted = ?, state_json = ?, updated_at = ?
                WHERE id = ?
                """,
                (
                    status,
                    output,
                    error,
                    step_count,
                    tool_calls_used,
                    total_tokens,
                    estimated_cost_usd,
                    compaction_count,
                    bytes_compacted,
                    json.dumps(state),
                    now,
                    run_id,
                ),
            )
            conn.commit()
        finally:
            conn.close()
    return _load_run(run_id) or {}


def start_run(
    agent_ref: str,
    prompt: str,
    actor: str = "admin",
    user_groups: Optional[List[str]] = None,
    dry_run: bool = False,
    bearer_token: Optional[str] = None,
    thread_id: Optional[str] = None,
    parent_thread_id: Optional[str] = None,
    parent_run_id: str = "",
    delegation_depth: int = 0,
    budget_override: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Create and execute a durable agent run."""
    ensure_initialized()
    policy = get_policy()
    if not policy.get("enabled", True):
        raise SubstrateError("Agent Substrate is disabled by global policy", status=403)
    if not (prompt or "").strip():
        raise SubstrateError("Prompt is required", status=400)

    agent = get_agent(agent_ref)
    if not agent or not agent["enabled"]:
        raise SubstrateError(f"Enabled agent '{agent_ref}' not found", status=404)

    if agent["allowed_groups"] and user_groups is not None:
        if "admin" not in user_groups and not set(agent["allowed_groups"]).intersection(set(user_groups)):
            raise SubstrateError("User group is not authorized to invoke this agent", status=403)

    run_id = f"run_{secrets.token_hex(6)}"
    tid = (thread_id or "").strip() or f"thr_{secrets.token_hex(6)}"
    now = int(time.time())
    sys_prompt = agent["system_prompt"]
    effective_budget = dict(budget_override or {})
    gov_pol = _fetch_effective_governance_policy(actor, user_groups)
    if isinstance(gov_pol, dict) and gov_pol.get("enabled"):
        imposed_sp = str((gov_pol.get("imposed_assets") or {}).get("imposed_system_prompt") or "").strip()
        if imposed_sp and imposed_sp not in sys_prompt:
            sys_prompt = f"{imposed_sp}\n\n{sys_prompt}"
        max_steps_rule = (gov_pol.get("rules") or {}).get("max_agent_steps")
        if max_steps_rule is not None:
            cur_max = int(effective_budget.get("max_steps") or agent["max_steps"])
            effective_budget["max_steps"] = min(cur_max, int(max_steps_rule))

    init_messages = [
        {"role": "system", "content": sys_prompt},
        {"role": "user", "content": prompt.strip()},
    ]
    state: Dict[str, Any] = {
        "messages": init_messages,
        "delegation_depth": int(delegation_depth),
    }
    if effective_budget:
        state["budget_override"] = effective_budget

    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                INSERT INTO runs (
                    id, thread_id, parent_thread_id, parent_run_id, agent_id, agent_slug, actor, user_groups_json,
                    prompt, status, output, error, model_used, step_count, tool_call_count,
                    total_tokens, estimated_cost_usd, compaction_count, bytes_compacted,
                    dry_run, state_json, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'running', '', '', ?, 0, 0, 0, 0.0, 0, 0, ?, ?, ?, ?)
                """,
                (
                    run_id,
                    tid,
                    parent_thread_id,
                    parent_run_id or "",
                    agent["id"],
                    agent["slug"],
                    actor or "anonymous",
                    json.dumps(user_groups or []),
                    prompt.strip(),
                    agent["model"],
                    1 if dry_run else 0,
                    json.dumps(state),
                    now,
                    now,
                ),
            )
            conn.commit()
        finally:
            conn.close()

    append_run_event(
        run_id,
        "run_started",
        {"agent_slug": agent["slug"], "actor": actor, "dry_run": bool(dry_run), "parent_run_id": parent_run_id or ""},
    )
    return _drive_run_loop(run_id, agent, bearer_token=bearer_token)


def fork_run(
    run_id: str,
    prompt: str,
    actor: str = "admin",
    user_groups: Optional[List[str]] = None,
    dry_run: bool = False,
    bearer_token: Optional[str] = None,
) -> Dict[str, Any]:
    """Branch a new durable run from an existing run's thread history."""
    ensure_initialized()
    orig = _load_run(run_id)
    if not orig:
        raise SubstrateError(f"Run '{run_id}' not found", status=404)
    if not (prompt or "").strip():
        raise SubstrateError("Fork prompt is required", status=400)
    agent = get_agent(orig["agent_id"]) or get_agent(orig["agent_slug"])
    if not agent or not agent["enabled"]:
        raise SubstrateError(f"Agent '{orig['agent_slug']}' not available", status=404)

    prior_msgs = list((orig.get("state") or {}).get("messages") or [])
    prior_msgs.append({"role": "user", "content": prompt.strip()})

    new_run_id = f"run_{secrets.token_hex(6)}"
    new_tid = f"thr_{secrets.token_hex(6)}"
    now = int(time.time())
    state = {"messages": prior_msgs}

    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                INSERT INTO runs (
                    id, thread_id, parent_thread_id, agent_id, agent_slug, actor, user_groups_json,
                    prompt, status, output, error, model_used, step_count, tool_call_count,
                    total_tokens, dry_run, state_json, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'running', '', '', ?, 0, 0, 0, ?, ?, ?, ?)
                """,
                (
                    new_run_id,
                    new_tid,
                    orig["thread_id"],
                    agent["id"],
                    agent["slug"],
                    actor or orig["actor"],
                    json.dumps(user_groups or []),
                    prompt.strip(),
                    agent["model"],
                    1 if dry_run else 0,
                    json.dumps(state),
                    now,
                    now,
                ),
            )
            conn.commit()
        finally:
            conn.close()

    append_run_event(
        new_run_id,
        "run_started",
        {"agent_slug": agent["slug"], "actor": actor or orig["actor"], "forked_from_run": run_id},
    )
    return _drive_run_loop(new_run_id, agent, bearer_token=bearer_token)


def decide_approval(
    approval_id: str,
    decision: str,
    decided_by: str = "admin",
    note: str = "",
    bearer_token: Optional[str] = None,
) -> Dict[str, Any]:
    """Approve or reject a pending Human-in-the-Loop gate and resume the run."""
    ensure_initialized()
    dec = (decision or "").strip().lower()
    if dec not in ("approved", "rejected"):
        raise SubstrateError("Decision must be 'approved' or 'rejected'", status=400)

    with _DB_LOCK:
        conn = _connect()
        try:
            apr = conn.execute("SELECT * FROM approvals WHERE id = ?", (approval_id,)).fetchone()
            if not apr:
                raise SubstrateError(f"Approval '{approval_id}' not found", status=404)
            if apr["status"] != "pending":
                raise SubstrateError(f"Approval '{approval_id}' already decided ({apr['status']})", status=409)
            now = int(time.time())
            conn.execute(
                "UPDATE approvals SET status = ?, decided_by = ?, decision_note = ?, decided_at = ? WHERE id = ?",
                (dec, decided_by or "admin", note.strip(), now, approval_id),
            )
            conn.commit()
            apr_dict = dict(conn.execute("SELECT * FROM approvals WHERE id = ?", (approval_id,)).fetchone())
        finally:
            conn.close()

    emit_siem_event(
        "AGENT_APPROVAL_DECIDED",
        severity=6 if dec == "approved" else 5,
        actor=decided_by,
        target=f"{apr_dict['agent_slug']}:{apr_dict['tool_name']}",
        outcome=dec.upper(),
        detail=f"Human {dec} approval {approval_id} for run {apr_dict['run_id']}",
        details={"approval_id": approval_id, "run_id": apr_dict["run_id"], "note": note[:120]},
    )

    run = _load_run(apr_dict["run_id"])
    if not run:
        return {"approval": apr_dict, "run": None}

    append_run_event(
        run["id"],
        "approval_decided",
        {"approval_id": approval_id, "decision": dec, "decided_by": decided_by, "note": note[:120]},
    )

    if dec == "rejected":
        state = run["state"]
        messages = state.get("messages") or []
        pending = state.pop("pending_action", None) or {}
        messages.append({
            "role": "tool",
            "tool_call_id": apr_dict["effect_id"],
            "name": apr_dict["tool_name"],
            "content": json.dumps({"ok": False, "rejected_by": decided_by, "note": note or "Rejected by human approver"}),
        })
        state["messages"] = messages
        now = int(time.time())
        final_out = f"Ejecución detenida: acción '{pending.get('tool_name', apr_dict['tool_name'])}' rechazada por {decided_by}."
        with _DB_LOCK:
            conn = _connect()
            try:
                conn.execute(
                    "UPDATE runs SET status = 'completed', output = ?, state_json = ?, updated_at = ? WHERE id = ?",
                    (final_out, json.dumps(state), now, run["id"]),
                )
                conn.commit()
            finally:
                conn.close()
        append_run_event(run["id"], "run_completed", {"reason": "approval_rejected"})
        return {"approval": apr_dict, "run": _load_run(run["id"])}

    agent = get_agent(run["agent_id"])
    if not agent:
        raise SubstrateError(f"Agent '{run['agent_id']}' no longer exists", status=404)
    resumed_run = _drive_run_loop(
        run["id"],
        agent,
        bearer_token=bearer_token,
        preapproved_effect_id=apr_dict["effect_id"],
    )
    return {"approval": apr_dict, "run": resumed_run}


def cancel_run(run_id: str) -> Dict[str, Any]:
    ensure_initialized()
    now = int(time.time())
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT id FROM runs WHERE id = ?", (run_id,)).fetchone()
            if not row:
                raise SubstrateError(f"Run '{run_id}' not found", status=404)
            conn.execute("UPDATE runs SET status = 'cancelled', updated_at = ? WHERE id = ?", (now, run_id))
            conn.execute(
                "UPDATE approvals SET status = 'rejected', decided_by = 'system', decision_note = 'Run cancelled', decided_at = ? "
                "WHERE run_id = ? AND status = 'pending'",
                (now, run_id),
            )
            conn.commit()
        finally:
            conn.close()
    return _load_run(run_id) or {}


def list_runs(limit: int = 30) -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute(
                "SELECT id, thread_id, parent_thread_id, COALESCE(parent_run_id, '') AS parent_run_id, "
                "agent_id, agent_slug, actor, prompt, status, output, error, model_used, "
                "step_count, tool_call_count, total_tokens, "
                "COALESCE(estimated_cost_usd, 0.0) AS estimated_cost_usd, "
                "COALESCE(compaction_count, 0) AS compaction_count, "
                "COALESCE(bytes_compacted, 0) AS bytes_compacted, "
                "dry_run, created_at, updated_at "
                "FROM runs ORDER BY created_at DESC LIMIT ?",
                (max(1, min(200, int(limit))),),
            ).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["dry_run"] = bool(d["dry_run"])
                out.append(d)
            return out
        finally:
            conn.close()


def get_run(run_id: str) -> Optional[Dict[str, Any]]:
    ensure_initialized()
    return _load_run(run_id)


def list_approvals(status_filter: Optional[str] = None) -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            if status_filter:
                rows = conn.execute(
                    "SELECT * FROM approvals WHERE status = ? ORDER BY created_at DESC LIMIT 100",
                    (status_filter,),
                ).fetchall()
            else:
                rows = conn.execute("SELECT * FROM approvals ORDER BY created_at DESC LIMIT 100").fetchall()
            return [dict(r) for r in rows]
        finally:
            conn.close()


# ==============================================================================
# SCHEDULER
# ==============================================================================

def list_schedules() -> List[Dict[str, Any]]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute("SELECT * FROM schedules ORDER BY created_at DESC").fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["enabled"] = bool(d["enabled"])
                out.append(d)
            return out
        finally:
            conn.close()


def upsert_schedule(data: Dict[str, Any], owner: str = "admin") -> Dict[str, Any]:
    ensure_initialized()
    name = str(data.get("name") or "").strip()
    agent_ref = str(data.get("agent_id") or "").strip()
    prompt = str(data.get("prompt") or "").strip()
    if not name or not agent_ref or not prompt:
        raise SubstrateError("Schedule 'name', 'agent_id', and 'prompt' are required")
    agent = get_agent(agent_ref)
    if not agent:
        raise SubstrateError(f"Agent '{agent_ref}' not found", status=404)

    interval_min = max(1, min(10080, int(data.get("interval_minutes") or 60)))
    enabled = 1 if data.get("enabled", True) else 0
    sid = str(data.get("id") or f"sch_{secrets.token_hex(6)}")
    now = int(time.time())
    next_run = now + interval_min * 60

    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                """
                INSERT INTO schedules (id, name, agent_id, prompt, owner, interval_minutes, enabled, next_run_at, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    agent_id = excluded.agent_id,
                    prompt = excluded.prompt,
                    interval_minutes = excluded.interval_minutes,
                    enabled = excluded.enabled,
                    next_run_at = excluded.next_run_at
                """,
                (sid, name, agent["id"], prompt, owner, interval_min, enabled, next_run, now),
            )
            conn.commit()
            row = conn.execute("SELECT * FROM schedules WHERE id = ?", (sid,)).fetchone()
            out = dict(row)
            out["enabled"] = bool(out["enabled"])
            return out
        finally:
            conn.close()


def delete_schedule(schedule_id: str) -> bool:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            cur = conn.execute("DELETE FROM schedules WHERE id = ?", (schedule_id,))
            conn.commit()
            return cur.rowcount > 0
        finally:
            conn.close()


def trigger_schedule(schedule_id: str, actor: str = "scheduler", dry_run: bool = False) -> Dict[str, Any]:
    ensure_initialized()
    with _DB_LOCK:
        conn = _connect()
        try:
            row = conn.execute("SELECT * FROM schedules WHERE id = ?", (schedule_id,)).fetchone()
            if not row:
                raise SubstrateError(f"Schedule '{schedule_id}' not found", status=404)
            sched = dict(row)
        finally:
            conn.close()

    run = start_run(
        agent_ref=sched["agent_id"],
        prompt=sched["prompt"],
        actor=actor or sched["owner"],
        user_groups=["admin"],
        dry_run=dry_run,
    )
    now = int(time.time())
    next_at = now + int(sched["interval_minutes"]) * 60
    with _DB_LOCK:
        conn = _connect()
        try:
            conn.execute(
                "UPDATE schedules SET last_run_at = ?, next_run_at = ?, last_run_id = ?, last_status = ? WHERE id = ?",
                (now, next_at, run["id"], run["status"], schedule_id),
            )
            conn.commit()
        finally:
            conn.close()
    return run


def check_due_schedules() -> List[str]:
    """Execute any enabled schedules whose next_run_at <= now."""
    ensure_initialized()
    now = int(time.time())
    with _DB_LOCK:
        conn = _connect()
        try:
            rows = conn.execute(
                "SELECT id FROM schedules WHERE enabled = 1 AND next_run_at <= ?",
                (now,),
            ).fetchall()
            due_ids = [r["id"] for r in rows]
        finally:
            conn.close()

    triggered: List[str] = []
    for sid in due_ids:
        try:
            trigger_schedule(sid, actor="scheduler", dry_run=False)
            triggered.append(sid)
        except Exception as exc:
            logger.warning("Scheduled run %s failed: %s", sid, exc)
    return triggered


# ==============================================================================
# AGGREGATE STATUS
# ==============================================================================

def get_status() -> Dict[str, Any]:
    ensure_initialized()
    policy = get_policy()
    agents = list_agents()
    connectors = list_connectors()
    runs = list_runs(limit=30)
    approvals = list_approvals()
    pending_approvals = [a for a in approvals if a["status"] == "pending"]
    artifacts = list_artifacts()
    documents = list_documents()
    memories = list_memories()
    schedules = list_schedules()
    datasets = list_datasets()
    with _DB_LOCK:
        conn = _connect()
        try:
            blobs_total = int(conn.execute("SELECT COUNT(*) FROM tool_blobs").fetchone()[0])
            events_total = int(conn.execute("SELECT COUNT(*) FROM run_events").fetchone()[0])
        finally:
            conn.close()

    return {
        "version": VERSION,
        "inference_base_url": INFERENCE_BASE_URL,
        "zero_bypass": True,
        "policy": policy,
        "stats": {
            "agents_total": len(agents),
            "agents_enabled": sum(1 for a in agents if a["enabled"]),
            "runs_total": len(runs),
            "pending_approvals": len(pending_approvals),
            "artifacts_total": len(artifacts),
            "documents_total": len(documents),
            "memories_total": len(memories),
            "schedules_total": len(schedules),
            "connectors_total": len(connectors),
            "datasets_total": len(datasets),
            "blobs_total": blobs_total,
            "events_total": events_total,
        },
        "tools": list(TOOL_CATALOG.values()),
        "agents": agents,
        "connectors": connectors,
        "approvals": approvals,
        "pending_approvals": pending_approvals,
        "runs": runs,
        "artifacts": artifacts,
        "documents": documents,
        "memories": memories,
        "schedules": schedules,
        "datasets": datasets,
    }
