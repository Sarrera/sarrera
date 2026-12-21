"""GPU & Host telemetry probe with first-class GPU emulation (`EMULATED_GPUS`).

Syntax for EMULATED_GPUS (comma-separated):
    <count>x<model>:<vram_gb>GB:<mode>
Examples:
    EMULATED_GPUS=2xRTX4090:24GB:mps
    EMULATED_GPUS=1xA100:80GB:mig
    EMULATED_GPUS=1xL4:16GB:exclusive

When `EMULATED_GPUS` is unset, probes real NVIDIA hardware via `nvidia-smi`.
When neither `EMULATED_GPUS` nor `nvidia-smi` is available, degrades cleanly
to `cpu_only` mode.
"""

from __future__ import annotations

import os
import re
import shutil
import socket
import subprocess
from typing import Any, Dict, List, Optional, Tuple

_SPEC_RE = re.compile(
    r"^\s*(?:(\d+)\s*x\s*)?([A-Za-z0-9_.\-]+)\s*:\s*(\d+(?:\.\d+)?)\s*(GB|MB|G|M)\s*(?::\s*([A-Za-z_]+))?\s*$",
    re.IGNORECASE,
)


def normalize_sharing_mode(raw: Optional[str]) -> str:
    val = str(raw or "mps").strip().lower()
    if val in ("exclusive", "excl", "full"):
        return "exclusive"
    if val in ("mig", "hardware_mig"):
        return "mig"
    if val in ("mps", "mps_soft_fraction", "time_slicing", "shared", "fraction"):
        return "mps_soft_fraction"
    return "mps_soft_fraction"


def parse_emulated_gpus_spec(spec: str, host_name: str = "") -> List[Dict[str, Any]]:
    raw = str(spec or "").strip()
    if not raw or raw.lower() in ("none", "off", "0", "cpu", "cpu_only"):
        return []
    tag = re.sub(r"[^a-zA-Z0-9]", "", host_name or socket.gethostname())[:10].upper() or "NODE"
    gpus: List[Dict[str, Any]] = []
    idx = 0
    for token in raw.split(","):
        tok = token.strip()
        if not tok:
            continue
        m = _SPEC_RE.match(tok)
        if not m:
            continue
        count = max(1, min(16, int(m.group(1) or "1")))
        model = m.group(2)
        size_val = float(m.group(3))
        unit = m.group(4).upper()
        vram_mb = int(round(size_val * 1024.0)) if unit.startswith("G") else int(round(size_val))
        mode = normalize_sharing_mode(m.group(5) or "mps")
        for _ in range(count):
            gpus.append({
                "index": idx,
                "id": f"gpu-emu-{idx}",
                "uuid": f"GPU-EMU-{tag}-{idx:02d}",
                "name": f"{model} (Emulated)",
                "vram_total_mb": vram_mb,
                "vram_used_mb": 0,
                "vram_free_mb": vram_mb,
                "allocated_fraction": 0.0,
                "utilization_pct": 0.0,
                "emulated": True,
                "sharing_mode": mode,
                "mig_enabled": mode == "mig",
                "mps_enabled": mode == "mps_soft_fraction",
                "workloads": [],
            })
            idx += 1
    return gpus


def _probe_nvidia_smi() -> List[Dict[str, Any]]:
    if not shutil.which("nvidia-smi"):
        return []
    try:
        proc = subprocess.run(
            [
                "nvidia-smi",
                "--query-gpu=index,uuid,name,memory.total,memory.used,memory.free,utilization.gpu",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout.strip():
            return []
    except Exception:
        return []

    default_mode = normalize_sharing_mode(os.environ.get("GPU_SHARING_MODE", "mps_soft_fraction"))
    gpus: List[Dict[str, Any]] = []
    for line in proc.stdout.strip().splitlines():
        parts = [p.strip() for p in line.split(",")]
        if len(parts) < 7:
            continue
        try:
            idx = int(parts[0])
            uuid = parts[1]
            name = parts[2]
            mem_total = int(float(parts[3]))
            mem_used = int(float(parts[4]))
            mem_free = int(float(parts[5]))
            util = float(parts[6])
        except ValueError:
            continue
        gpus.append({
            "index": idx,
            "id": f"gpu-{idx}",
            "uuid": uuid,
            "name": name,
            "vram_total_mb": mem_total,
            "vram_used_mb": mem_used,
            "vram_free_mb": mem_free,
            "allocated_fraction": 0.0,
            "utilization_pct": round(util, 1),
            "emulated": False,
            "sharing_mode": default_mode,
            "mig_enabled": default_mode == "mig",
            "mps_enabled": default_mode == "mps_soft_fraction",
            "workloads": [],
        })
    return gpus


def _apply_managed_allocations(
    gpus: List[Dict[str, Any]],
    managed_containers: Optional[List[Dict[str, Any]]],
) -> List[Dict[str, Any]]:
    """Overlay running Sarrera container GPU allocations onto GPU telemetry."""
    if not gpus or not managed_containers:
        return gpus
    by_id: Dict[str, Dict[str, Any]] = {str(g["id"]): g for g in gpus}
    by_uuid: Dict[str, Dict[str, Any]] = {str(g["uuid"]): g for g in gpus}
    by_idx: Dict[str, Dict[str, Any]] = {str(g["index"]): g for g in gpus}

    for c in managed_containers:
        state = str(c.get("State") or "").lower()
        if state != "running":
            continue
        labels = c.get("Labels") or {}
        raw_ids = str(labels.get("sarrera.gpu.ids") or "").strip()
        if not raw_ids:
            continue
        gpu_ids = [g.strip() for g in raw_ids.split(",") if g.strip()]
        if not gpu_ids:
            continue
        try:
            total_vram_mb = max(0, int(float(labels.get("sarrera.gpu.vram_mb") or 0)))
        except ValueError:
            total_vram_mb = 0
        try:
            total_frac = max(0.0, float(labels.get("sarrera.gpu.fraction") or 0.0))
        except ValueError:
            total_frac = 0.0

        per_gpu_vram = int(round(total_vram_mb / float(len(gpu_ids))))
        per_gpu_frac = min(1.0, total_frac / float(len(gpu_ids))) if total_frac > 0 else 1.0
        wid = str(labels.get("sarrera.workload.id") or c.get("Id", "")[:12])
        wname = str(labels.get("sarrera.workload.name") or wid)
        wproj = str(labels.get("sarrera.project.id") or "")

        for gid in gpu_ids:
            gpu = by_id.get(gid) or by_uuid.get(gid) or by_idx.get(gid)
            if not gpu:
                continue
            gpu["allocated_fraction"] = round(min(1.0, float(gpu.get("allocated_fraction", 0.0)) + per_gpu_frac), 3)
            gpu["workloads"].append({
                "workload_id": wid,
                "name": wname,
                "project_id": wproj,
                "fraction": round(per_gpu_frac, 3),
                "vram_mb": per_gpu_vram,
            })
            if gpu.get("emulated"):
                new_used = int(gpu["vram_used_mb"]) + per_gpu_vram
                gpu["vram_used_mb"] = min(int(gpu["vram_total_mb"]), new_used)
                gpu["vram_free_mb"] = max(0, int(gpu["vram_total_mb"]) - int(gpu["vram_used_mb"]))
                gpu["utilization_pct"] = round(min(100.0, float(gpu["allocated_fraction"]) * 82.0 + 6.0), 1)
    return gpus


def probe_gpus(
    managed_containers: Optional[List[Dict[str, Any]]] = None,
    emulated_spec: Optional[str] = None,
    host_name: str = "",
) -> Tuple[List[Dict[str, Any]], bool]:
    """Return `(gpus, emulated_mode)` combining real/emulated inventory and running allocations."""
    spec = emulated_spec if emulated_spec is not None else os.environ.get("EMULATED_GPUS", "")
    spec_clean = str(spec or "").strip()
    if spec_clean:
        gpus = parse_emulated_gpus_spec(spec_clean, host_name=host_name)
        return _apply_managed_allocations(gpus, managed_containers), len(gpus) > 0
    real_gpus = _probe_nvidia_smi()
    if real_gpus:
        return _apply_managed_allocations(real_gpus, managed_containers), False
    return [], False


def probe_host_resources() -> Dict[str, Any]:
    cpu_cores = os.cpu_count() or 2
    ram_total_mb = 4096
    ram_free_mb = 2048
    if os.path.exists("/proc/meminfo"):
        try:
            vals: Dict[str, int] = {}
            with open("/proc/meminfo", "r", encoding="utf-8") as f:
                for line in f:
                    parts = line.split()
                    if len(parts) >= 2 and parts[0].endswith(":"):
                        vals[parts[0][:-1]] = int(parts[1]) // 1024
            if vals.get("MemTotal"):
                ram_total_mb = vals["MemTotal"]
            if vals.get("MemAvailable"):
                ram_free_mb = vals["MemAvailable"]
            elif vals.get("MemFree"):
                ram_free_mb = vals["MemFree"]
        except Exception:
            pass
    disk_free_gb = 20.0
    try:
        usage = shutil.disk_usage("/")
        disk_free_gb = round(usage.free / float(1024 ** 3), 2)
    except Exception:
        pass
    return {
        "cpu_cores": cpu_cores,
        "ram_total_mb": ram_total_mb,
        "ram_free_mb": ram_free_mb,
        "disk_free_gb": disk_free_gb,
    }
