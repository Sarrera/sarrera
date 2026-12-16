"""Defense-in-Depth Isolated Python Code Sandbox (Non-Root, AST + Subprocess).

Executes deterministic data-analysis snippets in a fresh `python -I` subprocess inside
a temporary directory with:
- Strict AST import allowlist (`math`, `statistics`, `json`, `re`, `datetime`, etc.)
- Forbidden builtin & dunder introspection rejection (`eval`, `open`, `__subclasses__`, etc.)
- Empty environment (`env={}`), `resource.setrlimit` CPU/fsize/nofile bounds, and hard timeout
"""

from __future__ import annotations

import ast
import json
import subprocess
import sys
import tempfile
import time
from typing import Any, Dict, Optional

ALLOWED_IMPORTS = {
    "math",
    "statistics",
    "json",
    "re",
    "datetime",
    "collections",
    "itertools",
    "csv",
    "decimal",
    "fractions",
    "functools",
    "string",
}

FORBIDDEN_NAMES = {
    "eval",
    "exec",
    "compile",
    "__import__",
    "open",
    "input",
    "globals",
    "locals",
    "vars",
    "dir",
    "getattr",
    "setattr",
    "delattr",
    "hasattr",
    "breakpoint",
    "memoryview",
    "exit",
    "quit",
}

MAX_CODE_CHARS = 8000
MAX_OUTPUT_CHARS = 4000
MAX_INJECTED_DATA_BYTES = 2 * 1024 * 1024


class SandboxSecurityError(ValueError):
    """Raised when user/agent code violates sandbox AST security policy."""


def validate_sandbox_code(code: str) -> None:
    """Validate Python source via AST before spawning an isolated subprocess."""
    src = (code or "").strip()
    if not src:
        raise SandboxSecurityError("Sandbox code cannot be empty")
    if len(src) > MAX_CODE_CHARS:
        raise SandboxSecurityError(f"Sandbox code exceeds {MAX_CODE_CHARS} character limit")

    try:
        tree = ast.parse(src, mode="exec")
    except SyntaxError as exc:
        raise SandboxSecurityError(f"Syntax error: {exc}") from exc

    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                top = alias.name.split(".", 1)[0]
                if top not in ALLOWED_IMPORTS:
                    raise SandboxSecurityError(f"Disallowed import '{alias.name}'")
        elif isinstance(node, ast.ImportFrom):
            top = (node.module or "").split(".", 1)[0]
            if node.level != 0 or top not in ALLOWED_IMPORTS:
                raise SandboxSecurityError(f"Disallowed from-import '{node.module}'")
        elif isinstance(node, ast.Name):
            if node.id in FORBIDDEN_NAMES or node.id.startswith("__"):
                raise SandboxSecurityError(f"Disallowed identifier '{node.id}'")
        elif isinstance(node, ast.Attribute):
            if node.attr.startswith("__"):
                raise SandboxSecurityError(f"Disallowed dunder attribute '{node.attr}'")


_WRAPPER_TEMPLATE = r"""
import resource, sys, json

for lim_name, val in (("RLIMIT_CPU", 3), ("RLIMIT_FSIZE", 1048576), ("RLIMIT_NOFILE", 16)):
    lim = getattr(resource, lim_name, None)
    if lim is not None:
        try:
            soft, hard = resource.getrlimit(lim)
            target = val if hard == resource.RLIM_INFINITY else min(val, hard)
            resource.setrlimit(lim, (target, target))
        except Exception:
            pass

ALLOWED = set(json.loads(sys.argv[1]))
USER_CODE = sys.argv[2]
DATA = json.loads(sys.argv[3]) if len(sys.argv) > 3 else {}

def _safe_import(name, globals=None, locals=None, fromlist=(), level=0):
    top = str(name).split(".", 1)[0]
    if level != 0 or top not in ALLOWED:
        raise ImportError(f"Module '{name}' is blocked in Sarrera sandbox")
    return __import__(name, globals, locals, fromlist, level)

SAFE_BUILTINS = {
    "abs": abs, "all": all, "any": any, "bool": bool, "dict": dict,
    "enumerate": enumerate, "filter": filter, "float": float, "frozenset": frozenset,
    "int": int, "isinstance": isinstance, "len": len, "list": list, "map": map,
    "max": max, "min": min, "pow": pow, "print": print, "range": range,
    "repr": repr, "reversed": reversed, "round": round, "set": set,
    "slice": slice, "sorted": sorted, "str": str, "sum": sum, "tuple": tuple,
    "zip": zip, "Exception": Exception, "ValueError": ValueError,
    "TypeError": TypeError, "KeyError": KeyError, "ZeroDivisionError": ZeroDivisionError,
    "__import__": _safe_import,
}

exec(compile(USER_CODE, "<sarrera_sandbox>", "exec"), {"__builtins__": SAFE_BUILTINS, "DATA": DATA}, {})
"""


def run_python_sandbox(
    code: str,
    timeout_sec: float = 3.0,
    injected_data: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Execute AST-validated Python code inside an isolated `-I` subprocess."""
    validate_sandbox_code(code)
    serialized_data = json.dumps(injected_data or {}, ensure_ascii=False)
    if len(serialized_data.encode("utf-8")) > MAX_INJECTED_DATA_BYTES:
        raise SandboxSecurityError(f"Injected sandbox data exceeds {MAX_INJECTED_DATA_BYTES} byte limit")
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="sarrera_sbx_") as tmp_dir:
        try:
            proc = subprocess.run(
                [sys.executable, "-I", "-c", _WRAPPER_TEMPLATE, json.dumps(sorted(ALLOWED_IMPORTS)), code, serialized_data],
                cwd=tmp_dir,
                env={},
                capture_output=True,
                text=True,
                timeout=timeout_sec,
            )
            dur_ms = int((time.monotonic() - started) * 1000)
            return {
                "ok": proc.returncode == 0,
                "stdout": (proc.stdout or "")[:MAX_OUTPUT_CHARS],
                "stderr": (proc.stderr or "")[:MAX_OUTPUT_CHARS],
                "returncode": proc.returncode,
                "duration_ms": dur_ms,
            }
        except subprocess.TimeoutExpired:
            dur_ms = int((time.monotonic() - started) * 1000)
            return {
                "ok": False,
                "stdout": "",
                "stderr": f"Execution timed out after {timeout_sec}s",
                "returncode": 124,
                "duration_ms": dur_ms,
            }
