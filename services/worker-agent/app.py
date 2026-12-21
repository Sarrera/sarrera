"""Sarrera Worker Node Agent (`worker-agent`, port 8006).

Lightweight Zero-K8s compute node daemon running alongside Ollama/Magnitude on
each worker host. Communicates with the local Docker Engine ONLY over AF_UNIX
(`/var/run/docker.sock`), enforces container security hardening, and reports
real `nvidia-smi` or emulated (`EMULATED_GPUS`) GPU telemetry to `ai-workloads`.
"""

from __future__ import annotations

import hmac
import json
import logging
import os
import re
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional
from urllib.parse import parse_qs, urlparse

from docker_unix import DEFAULT_DOCKER_SOCK, DockerAPIError, DockerUnixClient
from gpu_telemetry import probe_gpus, probe_host_resources

VERSION = "1.17.0"
PORT = int(os.environ.get("PORT", "8006"))
NODE_NAME = os.environ.get("NODE_NAME", "").strip() or socket.gethostname()
NODE_ROLE = os.environ.get("NODE_ROLE", "gpu-worker").strip()
NODE_POOL = os.environ.get("NODE_POOL", "pool-gpu-premium").strip()
WORKLOAD_NETWORK = os.environ.get("WORKLOAD_NETWORK", "sarrera-user-workloads").strip()
WORKER_AGENT_TOKEN = os.environ.get("WORKER_AGENT_TOKEN", "").strip()
ALLOWED_IMAGE_PREFIXES_RAW = os.environ.get("ALLOWED_IMAGE_PREFIXES", "").strip()

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")
logger = logging.getLogger("sarrera.worker-agent")

_SAFE_NAME_RE = re.compile(r"[^a-zA-Z0-9_.-]")


def _sanitize_name(value: str, fallback: str = "workload") -> str:
    cleaned = _SAFE_NAME_RE.sub("-", str(value or "").strip()).strip("-.")
    return (cleaned or fallback)[:64]


def _allowed_image_prefixes() -> List[str]:
    if not ALLOWED_IMAGE_PREFIXES_RAW:
        return []
    return [p.strip() for p in ALLOWED_IMAGE_PREFIXES_RAW.split(",") if p.strip()]


def is_image_allowed(image: str, prefixes: Optional[List[str]] = None) -> bool:
    img = str(image or "").strip()
    if not img or " " in img or "\n" in img:
        return False
    allowed = _allowed_image_prefixes() if prefixes is None else prefixes
    if not allowed:
        return True
    return any(img.startswith(p) for p in allowed)


def build_hardened_container_config(payload: Dict[str, Any], emulated_gpus: bool) -> Dict[str, Any]:
    """Build a Docker Engine /containers/create payload with mandatory hardening."""
    workload_id = str(payload.get("workload_id") or "").strip()
    workload_name = str(payload.get("name") or workload_id).strip()
    project_id = str(payload.get("project_id") or "default").strip()
    image = str(payload.get("image") or "").strip()
    if not image:
        raise ValueError("image is required")
    if not is_image_allowed(image):
        raise ValueError(f"Image '{image}' is not permitted by ALLOWED_IMAGE_PREFIXES")

    cpu_cores = max(0.25, min(64.0, float(payload.get("cpu_cores") or 1.0)))
    ram_gb = max(0.25, min(512.0, float(payload.get("ram_gb") or 2.0)))
    gpu_ids = [str(g).strip() for g in (payload.get("gpu_ids") or []) if str(g).strip()]
    gpu_fraction = max(0.0, float(payload.get("gpu_fraction") or 0.0))
    vram_gb = max(0.0, float(payload.get("vram_gb") or 0.0))
    vram_mb = int(round(vram_gb * 1024.0))
    container_port = int(payload.get("container_port") or 0)

    env_map: Dict[str, str] = {}
    if isinstance(payload.get("env"), dict):
        for k, v in payload["env"].items():
            ks = str(k).strip()
            if ks:
                env_map[ks] = str(v)

    # Always inject Sarrera GPU metadata for observability and soft VRAM frameworks
    env_map["SARRERA_WORKLOAD_ID"] = workload_id
    env_map["SARRERA_WORKLOAD_NAME"] = workload_name
    env_map["SARRERA_PROJECT_ID"] = project_id
    env_map["SARRERA_GPU_EMULATED"] = "true" if emulated_gpus else "false"
    env_map["SARRERA_ASSIGNED_GPUS"] = ",".join(gpu_ids)
    env_map["SARRERA_GPU_FRACTION"] = f"{gpu_fraction:.2f}"
    env_map["SARRERA_VRAM_LIMIT_MB"] = str(vram_mb)
    if gpu_ids:
        frac_clamped = max(0.05, min(1.0, gpu_fraction if gpu_fraction > 0 else 1.0))
        env_map.setdefault("VLLM_GPU_MEMORY_UTILIZATION", f"{min(0.95, frac_clamped):.2f}")
        if vram_mb > 0:
            env_map.setdefault("PYTORCH_CUDA_ALLOC_CONF", f"max_split_size_mb:{max(128, min(1024, vram_mb // 8))}")
        if emulated_gpus:
            env_map.setdefault("CUDA_VISIBLE_DEVICES", "")

    volume_name = str(payload.get("volume_name") or "").strip()
    mount_path = str(payload.get("mount_path") or "/workspace").strip() or "/workspace"
    binds: List[str] = []
    if volume_name:
        binds.append(f"{_sanitize_name(volume_name)}:{mount_path}")

    labels: Dict[str, str] = {
        "sarrera.managed": "true",
        "sarrera.workload.id": workload_id,
        "sarrera.workload.name": workload_name,
        "sarrera.workload.kind": str(payload.get("kind") or "workspace"),
        "sarrera.project.id": project_id,
        "sarrera.owner": str(payload.get("owner") or "unknown"),
        "sarrera.gpu.ids": ",".join(gpu_ids),
        "sarrera.gpu.fraction": f"{gpu_fraction:.3f}",
        "sarrera.gpu.vram_mb": str(vram_mb),
        "sarrera.gpu.emulated": "true" if emulated_gpus else "false",
    }

    host_config: Dict[str, Any] = {
        "NetworkMode": WORKLOAD_NETWORK,
        "SecurityOpt": ["no-new-privileges:true"],
        "CapDrop": ["ALL"],
        "PidsLimit": int(payload.get("pids_limit") or 512),
        "Memory": int(ram_gb * (1024 ** 3)),
        "NanoCpus": int(cpu_cores * 1_000_000_000),
        "RestartPolicy": {"Name": "no"},
    }
    if binds:
        host_config["Binds"] = binds

    exposed_ports: Dict[str, Any] = {}
    if container_port > 0:
        port_key = f"{container_port}/tcp"
        exposed_ports[port_key] = {}
        host_config["PortBindings"] = {port_key: [{"HostIp": "0.0.0.0", "HostPort": ""}]}

    # Pass real NVIDIA DeviceRequests ONLY on physical GPU nodes
    if gpu_ids and not emulated_gpus:
        device_ids = [re.sub(r"^gpu-", "", gid) for gid in gpu_ids]
        host_config["DeviceRequests"] = [{
            "Driver": "nvidia",
            "Count": 0,
            "DeviceIDs": device_ids,
            "Capabilities": [["gpu"]],
        }]

    config: Dict[str, Any] = {
        "Image": image,
        "Env": [f"{k}={v}" for k, v in env_map.items()],
        "Labels": labels,
        "HostConfig": host_config,
        "WorkingDir": str(payload.get("working_dir") or mount_path),
    }
    if exposed_ports:
        config["ExposedPorts"] = exposed_ports
    cmd = payload.get("command")
    if isinstance(cmd, list) and cmd:
        config["Cmd"] = [str(part) for part in cmd]
    elif isinstance(cmd, str) and cmd.strip():
        config["Cmd"] = ["sh", "-c", cmd.strip()]
    entrypoint = payload.get("entrypoint")
    if isinstance(entrypoint, list) and entrypoint:
        config["Entrypoint"] = [str(part) for part in entrypoint]
    return config


class WorkerAgentApp:
    def __init__(
        self,
        docker_client: Any,
        token: str = WORKER_AGENT_TOKEN,
        emulated_spec: Optional[str] = None,
        node_name: str = NODE_NAME,
        node_role: str = NODE_ROLE,
        node_pool: str = NODE_POOL,
    ) -> None:
        self.docker = docker_client
        self.token = token
        self.emulated_spec = emulated_spec
        self.node_name = node_name
        self.node_role = node_role
        self.node_pool = node_pool

    def is_authorized(self, auth_header: str) -> bool:
        if not self.token:
            return True
        hdr = str(auth_header or "").strip()
        if hdr.lower().startswith("bearer "):
            presented = hdr.split(" ", 1)[1].strip()
        else:
            presented = hdr
        if not presented:
            return False
        return hmac.compare_digest(presented.encode("utf-8"), self.token.encode("utf-8"))

    def telemetry(self) -> Dict[str, Any]:
        managed: List[Dict[str, Any]] = []
        docker_ok = self.docker.ping()
        if docker_ok:
            try:
                managed = self.docker.list_managed_containers(include_stopped=True)
            except Exception as exc:
                logger.warning("Failed listing managed containers: %s", exc)
        gpus, emulated_mode = probe_gpus(
            managed_containers=managed,
            emulated_spec=self.emulated_spec,
            host_name=self.node_name,
        )
        host_res = probe_host_resources()
        return {
            "node_name": self.node_name,
            "role": self.node_role,
            "pool_id": self.node_pool,
            "version": VERSION,
            "docker_reachable": docker_ok,
            "emulated_gpu_mode": emulated_mode,
            "gpu_count": len(gpus),
            "gpus": gpus,
            "workload_network": WORKLOAD_NETWORK,
            "managed_containers": [
                {
                    "id": c.get("Id", ""),
                    "name": (c.get("Names") or [""])[0].lstrip("/"),
                    "image": c.get("Image", ""),
                    "state": c.get("State", ""),
                    "status": c.get("Status", ""),
                    "labels": c.get("Labels") or {},
                }
                for c in managed
            ],
            **host_res,
        }

    def launch_container(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        wid = _sanitize_name(str(payload.get("workload_id") or "wl"))
        wname = _sanitize_name(str(payload.get("name") or wid))
        cname = _sanitize_name(f"sarrera-wl-{wid}")
        volume_name = str(payload.get("volume_name") or "").strip()
        if volume_name:
            volume_name = _sanitize_name(volume_name)
            payload = dict(payload)
            payload["volume_name"] = volume_name

        # Detect whether node operates in emulated GPU mode
        _, emulated_mode = probe_gpus(
            managed_containers=[],
            emulated_spec=self.emulated_spec,
            host_name=self.node_name,
        )
        config = build_hardened_container_config(payload, emulated_gpus=emulated_mode)

        # Ensure isolated network & persistent volume
        self.docker.ensure_network(WORKLOAD_NETWORK, internal=False)
        if volume_name:
            self.docker.ensure_volume(volume_name, labels={
                "sarrera.workload.id": wid,
                "sarrera.project.id": str(payload.get("project_id") or "default"),
            })

        # Clean up stale container with same name if present
        existing = self.docker.inspect_container(cname)
        if existing:
            eid = str(existing.get("Id") or cname)
            self.docker.stop_container(eid, timeout=5)
            self.docker.remove_container(eid, force=True)

        # Pull image if missing
        self.docker.pull_image(config["Image"])

        cid = self.docker.create_container(cname, config)
        self.docker.start_container(cid)
        info = self.docker.inspect_container(cid) or {}
        host_port = _extract_host_port(info, int(payload.get("container_port") or 0))
        return {
            "status": "running",
            "container_id": cid,
            "container_name": cname,
            "host_port": host_port,
            "emulated_gpu_mode": emulated_mode,
            "node_name": self.node_name,
            "workload_name": wname,
        }


def _extract_host_port(inspect_data: Dict[str, Any], container_port: int) -> Optional[int]:
    if container_port <= 0:
        return None
    ports = (inspect_data.get("NetworkSettings") or {}).get("Ports") or {}
    bindings = ports.get(f"{container_port}/tcp") or []
    if isinstance(bindings, list) and bindings:
        hp = str(bindings[0].get("HostPort") or "").strip()
        if hp.isdigit():
            return int(hp)
    return None


def make_handler(agent_app: WorkerAgentApp):
    class WorkerAgentHandler(BaseHTTPRequestHandler):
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

        def _read_json(self) -> Dict[str, Any]:
            length = int(self.headers.get("Content-Length") or "0")
            if length <= 0:
                return {}
            if length > 4 * 1024 * 1024:
                raise ValueError("Request body exceeds 4 MiB limit")
            raw = self.rfile.read(length)
            parsed = json.loads(raw.decode("utf-8"))
            if not isinstance(parsed, dict):
                raise ValueError("JSON body must be an object")
            return parsed

        def _require_auth(self) -> bool:
            if not agent_app.is_authorized(self.headers.get("Authorization") or ""):
                self._send_json(401, {"error": "Unauthorized: invalid or missing WORKER_AGENT_TOKEN"})
                return False
            return True

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/") or "/"
            qs = parse_qs(parsed.query)

            if path in ("/health", "/"):
                return self._send_json(200, {
                    "status": "ok",
                    "service": "sarrera-worker-agent",
                    "version": VERSION,
                    "node_name": agent_app.node_name,
                    "docker_reachable": agent_app.docker.ping(),
                })

            if not self._require_auth():
                return

            try:
                if path == "/telemetry":
                    return self._send_json(200, agent_app.telemetry())

                parts = [p for p in path.split("/") if p]
                if len(parts) == 3 and parts[0] == "containers" and parts[2] == "inspect":
                    info = agent_app.docker.inspect_container(parts[1])
                    if not info:
                        return self._send_json(404, {"error": "Container not found"})
                    state = info.get("State") or {}
                    return self._send_json(200, {
                        "id": info.get("Id"),
                        "name": str(info.get("Name") or "").lstrip("/"),
                        "status": state.get("Status", "unknown"),
                        "running": bool(state.get("Running", False)),
                        "exit_code": int(state.get("ExitCode", 0) or 0),
                        "ports": (info.get("NetworkSettings") or {}).get("Ports") or {},
                    })

                if len(parts) == 3 and parts[0] == "containers" and parts[2] == "logs":
                    tail = int((qs.get("tail") or ["200"])[0])
                    logs = agent_app.docker.container_logs(parts[1], tail=tail)
                    return self._send_json(200, {"container_id": parts[1], "logs": logs})

                return self._send_json(404, {"error": f"Unknown endpoint: {path}"})
            except DockerAPIError as exc:
                return self._send_json(502, {"error": exc.message, "docker_status": exc.status})
            except Exception as exc:
                logger.exception("GET error")
                return self._send_json(500, {"error": str(exc)})

        def do_POST(self) -> None:
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/") or "/"
            if not self._require_auth():
                return
            try:
                body = self._read_json()
                if path == "/containers/launch":
                    result = agent_app.launch_container(body)
                    return self._send_json(201, result)

                parts = [p for p in path.split("/") if p]
                if len(parts) == 3 and parts[0] == "containers" and parts[2] == "stop":
                    cid = parts[1]
                    timeout_sec = int(body.get("timeout_sec") or 15)
                    agent_app.docker.stop_container(cid, timeout=timeout_sec)
                    if body.get("remove"):
                        agent_app.docker.remove_container(cid, force=bool(body.get("force")))
                    return self._send_json(200, {"status": "stopped", "container_id": cid})

                if len(parts) == 3 and parts[0] == "containers" and parts[2] == "remove":
                    cid = parts[1]
                    agent_app.docker.remove_container(cid, force=bool(body.get("force", True)))
                    if body.get("remove_volume") and body.get("volume_name"):
                        agent_app.docker.remove_volume(str(body["volume_name"]), force=True)
                    return self._send_json(200, {"status": "removed", "container_id": cid})

                return self._send_json(404, {"error": f"Unknown endpoint: {path}"})
            except ValueError as exc:
                return self._send_json(400, {"error": str(exc)})
            except DockerAPIError as exc:
                return self._send_json(502, {"error": exc.message, "docker_status": exc.status})
            except Exception as exc:
                logger.exception("POST error")
                return self._send_json(500, {"error": str(exc)})

    return WorkerAgentHandler


def main() -> None:
    docker_client = DockerUnixClient(sock_path=DEFAULT_DOCKER_SOCK)
    app = WorkerAgentApp(docker_client=docker_client)
    server = ThreadingHTTPServer(("0.0.0.0", PORT), make_handler(app))
    logger.info(
        "Sarrera Worker Agent v%s listening on :%d (node=%s pool=%s sock=%s auth=%s)",
        VERSION, PORT, app.node_name, app.node_pool, DEFAULT_DOCKER_SOCK,
        "enabled" if app.token else "OPEN",
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
