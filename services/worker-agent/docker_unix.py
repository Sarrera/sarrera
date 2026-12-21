"""Zero-dependency Docker Engine client over AF_UNIX socket (Python 3.9+ stdlib).

Connects exclusively to a local Unix socket (e.g. /var/run/docker.sock) — never
over TCP — plus an InMemoryMockDocker implementation for unit tests.
"""

from __future__ import annotations

import http.client
import json
import os
import socket
import threading
import time
import urllib.parse
from typing import Any, Dict, List, Optional, Tuple

DEFAULT_DOCKER_SOCK = os.environ.get("DOCKER_SOCK", "/var/run/docker.sock")
API_PREFIX = os.environ.get("DOCKER_API_PREFIX", "")


class DockerAPIError(RuntimeError):
    def __init__(self, status: int, message: str) -> None:
        super().__init__(f"Docker API HTTP {status}: {message}")
        self.status = status
        self.message = message


class UnixHTTPConnection(http.client.HTTPConnection):
    """HTTP/1.1 client speaking directly over a Unix domain socket."""

    def __init__(self, sock_path: str, timeout: float = 30.0) -> None:
        super().__init__("localhost", timeout=timeout)
        self.sock_path = sock_path

    def connect(self) -> None:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(self.timeout)
        sock.connect(self.sock_path)
        self.sock = sock


def _demux_docker_logs(raw: bytes) -> str:
    """Decode Docker multiplexed stdout/stderr stream (8-byte header) or raw TTY."""
    if not raw:
        return ""
    pos = 0
    total = len(raw)
    chunks: List[bytes] = []
    # Multiplexed header starts with stream id 0/1/2 followed by 3 zero bytes
    if total >= 8 and raw[0] in (0, 1, 2) and raw[1:4] == b"\x00\x00\x00":
        while pos + 8 <= total:
            stream_type = raw[pos]
            if stream_type not in (0, 1, 2) or raw[pos + 1:pos + 4] != b"\x00\x00\x00":
                chunks.append(raw[pos:])
                break
            size = int.from_bytes(raw[pos + 4:pos + 8], "big")
            pos += 8
            if size < 0 or pos + size > total:
                chunks.append(raw[pos:])
                break
            chunks.append(raw[pos:pos + size])
            pos += size
        return b"".join(chunks).decode("utf-8", errors="replace")
    return raw.decode("utf-8", errors="replace")


class DockerUnixClient:
    """Minimal Docker Engine REST API client over AF_UNIX."""

    def __init__(self, sock_path: str = DEFAULT_DOCKER_SOCK, timeout: float = 60.0) -> None:
        self.sock_path = sock_path
        self.timeout = timeout

    def _request(
        self,
        method: str,
        path: str,
        body: Optional[Dict[str, Any]] = None,
        timeout: Optional[float] = None,
        expect_json: bool = True,
    ) -> Tuple[int, Any]:
        conn = UnixHTTPConnection(self.sock_path, timeout=timeout or self.timeout)
        headers: Dict[str, str] = {"Host": "localhost"}
        payload: Optional[bytes] = None
        if body is not None:
            payload = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
            headers["Content-Length"] = str(len(payload))
        try:
            conn.request(method.upper(), path, body=payload, headers=headers)
            resp = conn.getresponse()
            raw = resp.read()
            status = resp.status
        finally:
            conn.close()

        if status >= 400:
            msg = raw.decode("utf-8", errors="replace")[:500]
            try:
                parsed = json.loads(msg)
                if isinstance(parsed, dict) and parsed.get("message"):
                    msg = str(parsed["message"])
            except Exception:
                pass
            raise DockerAPIError(status, msg)

        if not expect_json:
            return status, raw
        if not raw:
            return status, {}
        text = raw.decode("utf-8", errors="replace").strip()
        if not text:
            return status, {}
        try:
            return status, json.loads(text)
        except Exception:
            return status, text

    def ping(self) -> bool:
        try:
            status, _ = self._request("GET", "/_ping", timeout=3.0, expect_json=False)
            return status == 200
        except Exception:
            return False

    def ensure_network(self, name: str, internal: bool = False) -> str:
        try:
            _, data = self._request("GET", f"{API_PREFIX}/networks/{urllib.parse.quote(name, safe='')}")
            return str(data.get("Id") or name)
        except DockerAPIError as exc:
            if exc.status != 404:
                raise
        _, created = self._request(
            "POST",
            f"{API_PREFIX}/networks/create",
            body={
                "Name": name,
                "Driver": "bridge",
                "CheckDuplicate": True,
                "Internal": bool(internal),
                "Labels": {"sarrera.managed": "true", "sarrera.role": "user-workloads"},
            },
        )
        return str(created.get("Id") or name)

    def ensure_volume(self, name: str, labels: Optional[Dict[str, str]] = None) -> str:
        try:
            _, data = self._request("GET", f"{API_PREFIX}/volumes/{urllib.parse.quote(name, safe='')}")
            return str(data.get("Name") or name)
        except DockerAPIError as exc:
            if exc.status != 404:
                raise
        lbls = {"sarrera.managed": "true"}
        if labels:
            lbls.update(labels)
        _, created = self._request(
            "POST",
            f"{API_PREFIX}/volumes/create",
            body={"Name": name, "Labels": lbls},
        )
        return str(created.get("Name") or name)

    def image_exists(self, image: str) -> bool:
        try:
            self._request("GET", f"{API_PREFIX}/images/{urllib.parse.quote(image, safe='')}/json", timeout=10.0)
            return True
        except DockerAPIError as exc:
            if exc.status == 404:
                return False
            raise

    def pull_image(self, image: str, timeout: float = 300.0) -> None:
        if self.image_exists(image):
            return
        if ":" in image.split("/")[-1]:
            repo, tag = image.rsplit(":", 1)
        else:
            repo, tag = image, "latest"
        qs = urllib.parse.urlencode({"fromImage": repo, "tag": tag})
        self._request("POST", f"{API_PREFIX}/images/create?{qs}", timeout=timeout, expect_json=False)

    def create_container(self, name: str, config: Dict[str, Any]) -> str:
        qs = urllib.parse.urlencode({"name": name})
        _, data = self._request("POST", f"{API_PREFIX}/containers/create?{qs}", body=config)
        return str(data.get("Id") or "")

    def start_container(self, cid: str) -> None:
        self._request("POST", f"{API_PREFIX}/containers/{urllib.parse.quote(cid, safe='')}/start")

    def stop_container(self, cid: str, timeout: int = 15) -> None:
        qs = urllib.parse.urlencode({"t": str(max(1, int(timeout)))})
        try:
            self._request(
                "POST",
                f"{API_PREFIX}/containers/{urllib.parse.quote(cid, safe='')}/stop?{qs}",
                timeout=max(10.0, float(timeout) + 15.0),
            )
        except DockerAPIError as exc:
            if exc.status in (304, 404):
                return
            raise

    def remove_container(self, cid: str, force: bool = False) -> None:
        qs = urllib.parse.urlencode({"force": "true" if force else "false"})
        try:
            self._request("DELETE", f"{API_PREFIX}/containers/{urllib.parse.quote(cid, safe='')}/?{qs}".replace("/?", "?"))
        except DockerAPIError as exc:
            if exc.status == 404:
                return
            raise

    def remove_volume(self, name: str, force: bool = False) -> None:
        qs = urllib.parse.urlencode({"force": "true" if force else "false"})
        try:
            self._request("DELETE", f"{API_PREFIX}/volumes/{urllib.parse.quote(name, safe='')}?{qs}")
        except DockerAPIError as exc:
            if exc.status == 404:
                return
            raise

    def inspect_container(self, cid: str) -> Optional[Dict[str, Any]]:
        try:
            _, data = self._request("GET", f"{API_PREFIX}/containers/{urllib.parse.quote(cid, safe='')}/json")
            return data if isinstance(data, dict) else None
        except DockerAPIError as exc:
            if exc.status == 404:
                return None
            raise

    def list_managed_containers(self, include_stopped: bool = True) -> List[Dict[str, Any]]:
        flt = json.dumps({"label": ["sarrera.managed=true"]})
        qs = urllib.parse.urlencode({
            "all": "true" if include_stopped else "false",
            "filters": flt,
        })
        _, data = self._request("GET", f"{API_PREFIX}/containers/json?{qs}")
        if not isinstance(data, list):
            return []
        return data

    def container_logs(self, cid: str, tail: int = 200) -> str:
        qs = urllib.parse.urlencode({
            "stdout": "true",
            "stderr": "true",
            "timestamps": "true",
            "tail": str(max(1, min(2000, int(tail)))),
        })
        try:
            _, raw = self._request(
                "GET",
                f"{API_PREFIX}/containers/{urllib.parse.quote(cid, safe='')}/logs?{qs}",
                expect_json=False,
                timeout=15.0,
            )
            return _demux_docker_logs(raw if isinstance(raw, bytes) else str(raw).encode("utf-8"))
        except DockerAPIError as exc:
            if exc.status == 404:
                return ""
            raise

    def container_stats(self, cid: str) -> Dict[str, Any]:
        try:
            _, data = self._request(
                "GET",
                f"{API_PREFIX}/containers/{urllib.parse.quote(cid, safe='')}/stats?stream=false",
                timeout=8.0,
            )
            return data if isinstance(data, dict) else {}
        except Exception:
            return {}


class InMemoryMockDocker:
    """In-memory mock Docker backend for deterministic unit tests without a daemon."""

    def __init__(self) -> None:
        self._lock = threading.RLock()
        self.networks: Dict[str, Dict[str, Any]] = {}
        self.volumes: Dict[str, Dict[str, Any]] = {}
        self.images: set[str] = set()
        self.containers: Dict[str, Dict[str, Any]] = {}
        self.logs: Dict[str, List[str]] = {}
        self._next_port = 32768
        self._counter = 1

    def ping(self) -> bool:
        return True

    def ensure_network(self, name: str, internal: bool = False) -> str:
        with self._lock:
            self.networks.setdefault(name, {"Id": f"net-{name}", "Name": name, "Internal": internal})
            return self.networks[name]["Id"]

    def ensure_volume(self, name: str, labels: Optional[Dict[str, str]] = None) -> str:
        with self._lock:
            self.volumes.setdefault(name, {"Name": name, "Labels": dict(labels or {})})
            return name

    def image_exists(self, image: str) -> bool:
        return True

    def pull_image(self, image: str, timeout: float = 300.0) -> None:
        with self._lock:
            self.images.add(image)

    def create_container(self, name: str, config: Dict[str, Any]) -> str:
        with self._lock:
            cid = f"mockcid{self._counter:08d}"
            self._counter += 1
            ports: Dict[str, Any] = {}
            port_bindings = (config.get("HostConfig") or {}).get("PortBindings") or {}
            for cport in port_bindings.keys():
                hp = str(self._next_port)
                self._next_port += 1
                ports[cport] = [{"HostIp": "0.0.0.0", "HostPort": hp}]
            self.containers[cid] = {
                "Id": cid,
                "Name": f"/{name}",
                "Names": [f"/{name}"],
                "Config": dict(config),
                "HostConfig": dict(config.get("HostConfig") or {}),
                "Labels": dict(config.get("Labels") or {}),
                "Image": config.get("Image", ""),
                "Created": int(time.time()),
                "State": "created",
                "StateObj": {
                    "Status": "created",
                    "Running": False,
                    "ExitCode": 0,
                    "StartedAt": "",
                    "FinishedAt": "",
                },
                "NetworkSettings": {"Ports": ports},
            }
            self.logs[cid] = [f"[mock] container {name} created from {config.get('Image', '')}"]
            return cid

    def start_container(self, cid: str) -> None:
        with self._lock:
            c = self.containers.get(cid)
            if not c:
                raise DockerAPIError(404, "container not found")
            c["State"] = "running"
            c["StateObj"]["Status"] = "running"
            c["StateObj"]["Running"] = True
            c["StateObj"]["StartedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            self.logs.setdefault(cid, []).append(f"[mock] container {cid} started")

    def stop_container(self, cid: str, timeout: int = 15) -> None:
        with self._lock:
            c = self.containers.get(cid)
            if not c:
                return
            c["State"] = "exited"
            c["StateObj"]["Status"] = "exited"
            c["StateObj"]["Running"] = False
            c["StateObj"]["ExitCode"] = 0
            c["StateObj"]["FinishedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            self.logs.setdefault(cid, []).append(f"[mock] container {cid} stopped (SIGTERM grace={timeout}s)")

    def remove_container(self, cid: str, force: bool = False) -> None:
        with self._lock:
            self.containers.pop(cid, None)
            self.logs.pop(cid, None)

    def remove_volume(self, name: str, force: bool = False) -> None:
        with self._lock:
            self.volumes.pop(name, None)

    def inspect_container(self, cid: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            c = self.containers.get(cid)
            if not c:
                return None
            return {
                "Id": c["Id"],
                "Name": c["Name"],
                "Config": c["Config"],
                "HostConfig": c["HostConfig"],
                "State": dict(c["StateObj"]),
                "NetworkSettings": dict(c["NetworkSettings"]),
            }

    def list_managed_containers(self, include_stopped: bool = True) -> List[Dict[str, Any]]:
        with self._lock:
            out: List[Dict[str, Any]] = []
            for c in self.containers.values():
                if (c.get("Labels") or {}).get("sarrera.managed") != "true":
                    continue
                if not include_stopped and c["State"] != "running":
                    continue
                out.append({
                    "Id": c["Id"],
                    "Names": c["Names"],
                    "Image": c["Image"],
                    "State": c["State"],
                    "Status": c["StateObj"]["Status"],
                    "Labels": dict(c["Labels"]),
                    "Created": c["Created"],
                    "Ports": c["NetworkSettings"]["Ports"],
                })
            return out

    def container_logs(self, cid: str, tail: int = 200) -> str:
        with self._lock:
            lines = self.logs.get(cid) or []
            return "\n".join(lines[-tail:])

    def container_stats(self, cid: str) -> Dict[str, Any]:
        return {}
