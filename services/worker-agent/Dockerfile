FROM python:3.12-alpine

LABEL org.opencontainers.image.title="Sarrera Worker Node Agent" \
      org.opencontainers.image.description="Zero-K8s Docker AF_UNIX Workload Executor & Real/Emulated GPU Telemetry Agent" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.17.0"

WORKDIR /app

COPY docker_unix.py /app/docker_unix.py
COPY gpu_telemetry.py /app/gpu_telemetry.py
COPY app.py /app/app.py

ENV PORT=8006 \
    DOCKER_SOCK=/var/run/docker.sock \
    WORKLOAD_NETWORK=sarrera-user-workloads \
    PYTHONUNBUFFERED=1

EXPOSE 8006

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8006/health || exit 1

CMD ["python", "/app/app.py"]
