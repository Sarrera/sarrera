#!/usr/bin/env python3
"""Sarrera CLI (`sarrera`) — Run:ai-style Zero-K8s Workloads CLI (Python 3.9+ stdlib)."""

from __future__ import annotations

import argparse
import json
import os
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, List, Optional

VERSION = "1.17.0"
CONFIG_PATH = os.path.expanduser(os.environ.get("SARRERA_CONFIG", "~/.sarrera/config.json"))


def load_config() -> Dict[str, Any]:
    cfg: Dict[str, Any] = {"url": "https://sarrera.local", "token": "", "insecure": False}
    if os.path.exists(CONFIG_PATH):
        try:
            with open(CONFIG_PATH, "r", encoding="utf-8") as f:
                data = json.load(f)
            if isinstance(data, dict):
                cfg.update(data)
        except Exception:
            pass
    if os.environ.get("SARRERA_URL"):
        cfg["url"] = os.environ["SARRERA_URL"]
    if os.environ.get("SARRERA_API_TOKEN"):
        cfg["token"] = os.environ["SARRERA_API_TOKEN"]
    if os.environ.get("SARRERA_INSECURE", "").lower() in ("1", "true", "yes"):
        cfg["insecure"] = True
    return cfg


def save_config(cfg: Dict[str, Any]) -> None:
    os.makedirs(os.path.dirname(os.path.abspath(CONFIG_PATH)), exist_ok=True)
    with open(CONFIG_PATH, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)
    try:
        os.chmod(CONFIG_PATH, 0o600)
    except OSError:
        pass


class SarreraWorkloadsClient:
    def __init__(self, base_url: str, token: str = "", insecure: bool = False) -> None:
        self.base_url = base_url.rstrip("/")
        self.token = token.strip()
        self.ssl_ctx = ssl._create_unverified_context() if insecure else None

    def request(self, method: str, path: str, body: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        url = f"{self.base_url}/admin/workloads{path}"
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}" if not self.token.lower().startswith("bearer ") else self.token
        req = urllib.request.Request(url, data=data, method=method.upper(), headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=30.0, context=self.ssl_ctx) as resp:
                raw = resp.read().decode("utf-8") or "{}"
                return json.loads(raw)
        except urllib.error.HTTPError as exc:
            err = exc.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"HTTP {exc.code} {method} {path}: {err[:400]}") from exc


def _print_workloads_table(items: List[Dict[str, Any]]) -> None:
    if not items:
        print("No workloads found.")
        return
    print(f"{'ID':<18} {'NAME':<20} {'TYPE':<10} {'STATUS':<10} {'GPU/VRAM':<14} {'NODE':<16} {'REASON'}")
    for w in items:
        gv = f"{w.get('gpu_fraction', 0)}/{w.get('vram_gb', 0)}G" + ("*" if w.get("emulated_gpu") else "")
        print(f"{w.get('id',''):<18} {w.get('name',''):<20} {w.get('kind',''):<10} {w.get('status',''):<10} {gv:<14} {w.get('node_name','-'):<16} {w.get('status_reason','')}")


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="sarrera", description=f"Sarrera Zero-K8s AI Workloads CLI v{VERSION}")
    p.add_argument("--version", action="version", version=f"sarrera {VERSION}")
    p.add_argument("--url", help="Override Sarrera base URL")
    p.add_argument("--token", help="Override Service Account token (sarrera_sa_...)")
    p.add_argument("--insecure", action="store_true", help="Skip TLS verification (self-signed local CA)")
    sub = p.add_subparsers(dest="cmd", required=True)

    pl = sub.add_parser("login", help="Save Sarrera endpoint and Service Account token")
    pl.add_argument("--url", dest="login_url", required=True)
    pl.add_argument("--token", dest="login_token", required=True)
    pl.add_argument("--insecure", dest="login_insecure", action="store_true")

    sub.add_parser("status", help="Show cluster workloads & GPU overview")
    pgpu = sub.add_parser("gpu", help="GPU telemetry commands")
    pgpu.add_subparsers(dest="gpu_cmd", required=True).add_parser("status", help="List worker GPUs (real or emulated)")

    pproj = sub.add_parser("project", help="Project quota commands")
    pproj.add_subparsers(dest="project_cmd", required=True).add_parser("list", help="List projects and GPU quotas")

    ptpl = sub.add_parser("template", help="Template catalog commands")
    ptpl.add_subparsers(dest="template_cmd", required=True).add_parser("list", help="List 1-click templates")

    for kind in ("workspace", "training", "inference"):
        pk = sub.add_parser(kind, help=f"Manage {kind} workloads")
        ksub = pk.add_subparsers(dest="action", required=True)

        ps = ksub.add_parser("submit", help=f"Submit a new {kind} workload")
        ps.add_argument("name", help="Workload name")
        ps.add_argument("-p", "--project", default="proj-ai-research", help="Target project ID")
        ps.add_argument("--template", help="Template ID")
        ps.add_argument("--env", dest="env_id", help="Environment ID")
        ps.add_argument("-i", "--image", help="Container image override")
        ps.add_argument("--compute", help="Compute profile ID")
        ps.add_argument("--gpu", type=float, help="GPU fraction or count (e.g. 0.5, 1, 2)")
        ps.add_argument("--vram", type=float, help="VRAM limit in GB")
        ps.add_argument("--git", help="Git repository URL to mount/reference")
        ps.add_argument("--port", type=int, help="Serving/workspace container port")
        ps.add_argument("--model-alias", help="LiteLLM Gateway model alias (inference)")
        ps.add_argument("--idle-timeout", type=int, help="Auto-pause idle timeout in minutes (workspace)")

        ksub.add_parser("list", help=f"List {kind} workloads")
        for act in ("logs", "pause", "resume", "stop", "delete", "open"):
            pa = ksub.add_parser(act, help=f"{act.title()} a {kind} workload")
            pa.add_argument("id", help="Workload ID")
            if act == "logs":
                pa.add_argument("--tail", type=int, default=200)

    return p


def main(argv: Optional[List[str]] = None) -> int:
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    extra_cmd: List[str] = []
    if "--" in raw_argv:
        sep = raw_argv.index("--")
        extra_cmd = raw_argv[sep + 1:]
        raw_argv = raw_argv[:sep]
    parser = build_parser()
    args = parser.parse_args(raw_argv)

    if args.cmd == "login":
        cfg = {"url": args.login_url.rstrip("/"), "token": args.login_token, "insecure": bool(args.login_insecure)}
        save_config(cfg)
        print(f"Saved Sarrera config to {CONFIG_PATH} ({cfg['url']})")
        return 0

    cfg = load_config()
    url = args.url or cfg.get("url") or "https://sarrera.local"
    token = args.token if args.token is not None else (cfg.get("token") or "")
    insecure = bool(args.insecure or cfg.get("insecure"))
    client = SarreraWorkloadsClient(url, token=token, insecure=insecure)

    if args.cmd == "status":
        ov = client.request("GET", "/overview?refresh=1")
        print(json.dumps(ov, indent=2))
        return 0

    if args.cmd == "gpu":
        res = client.request("GET", "/workers/telemetry?refresh=1")
        for w in res.get("workers") or []:
            mode = "EMULATED" if w.get("emulated_gpu_mode") else "NATIVE"
            state = "ONLINE" if w.get("reachable") else "OFFLINE"
            print(f"[{w['node_name']}] {state} ({mode}) pool={w.get('pool_id')}")
            for g in w.get("gpus") or []:
                print(f"  - {g['id']} {g['name']}: {g['vram_used_mb']}/{g['vram_total_mb']} MB ({g['sharing_mode']}, alloc={g['allocated_fraction']})")
        return 0

    if args.cmd == "project":
        res = client.request("GET", "/projects")
        for p in res.get("projects") or []:
            print(f"{p['id']:<20} {p['status']:<10} GPUs={p['allocated_gpus']}/{p['deserved_gpus']} (limit {p['limit_gpus']}) pool={p['pool_id']}")
        return 0

    if args.cmd == "template":
        res = client.request("GET", "/templates")
        for t in res.get("templates") or []:
            print(f"{t['id']:<22} [{t['kind']:<9}] {t['name']}")
        return 0

    if args.cmd in ("workspace", "training", "inference"):
        kind = args.cmd
        act = args.action
        if act == "list":
            res = client.request("GET", f"/workloads?type={kind}")
            _print_workloads_table(res.get("workloads") or [])
            return 0
        if act == "submit":
            body: Dict[str, Any] = {"name": args.name, "kind": kind, "project_id": args.project}
            if args.template:
                body["template_id"] = args.template
            if args.env_id:
                body["environment_id"] = args.env_id
            if args.image:
                body["image"] = args.image
            if args.compute:
                body["compute_profile_id"] = args.compute
            if args.gpu is not None:
                body["gpu_fraction"] = args.gpu
            if args.vram is not None:
                body["vram_gb"] = args.vram
            if args.git:
                body["git_repo"] = args.git
            if args.port is not None:
                body["container_port"] = args.port
            if args.model_alias:
                body["model_alias"] = args.model_alias
            if args.idle_timeout is not None:
                body["idle_timeout_min"] = args.idle_timeout
            if extra_cmd:
                body["command"] = extra_cmd
            res = client.request("POST", "/workloads", body=body)
            wl = res.get("workload") or res
            print(f"Submitted {wl.get('id')} ({wl.get('name')}) status={wl.get('status')}")
            if kind == "workspace":
                print(f"Access URL: {url.rstrip('/')}/ws/{wl.get('id')}/")
            return 0
        if act == "open":
            print(f"{url.rstrip('/')}/ws/{args.id}/")
            return 0
        if act == "logs":
            res = client.request("GET", f"/workloads/{urllib.parse.quote(args.id, safe='')}/logs?tail={args.tail}")
            print(res.get("logs") or "")
            return 0
        if act in ("pause", "resume", "stop", "delete"):
            res = client.request("POST", f"/workloads/{urllib.parse.quote(args.id, safe='')}/{act}", body={})
            print(json.dumps(res, indent=2))
            return 0

    return 1


if __name__ == "__main__":
    raise SystemExit(main())
