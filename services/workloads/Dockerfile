FROM python:3.12-alpine

LABEL org.opencontainers.image.title="Sarrera AI Workloads Control Plane" \
      org.opencontainers.image.description="Zero-K8s Run:ai-style Workspaces, Training, Inference, Fair-Share Scheduler & WS Proxy" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.17.0"

RUN adduser -D -u 10001 sarrera && mkdir -p /data && chown -R sarrera:sarrera /data

WORKDIR /app

COPY workloads_engine.py /app/workloads_engine.py
COPY scheduler.py /app/scheduler.py
COPY ws_proxy.py /app/ws_proxy.py
COPY app.py /app/app.py
RUN chown -R sarrera:sarrera /app

USER sarrera

ENV PORT=8005 \
    WORKLOADS_DB_PATH=/data/sarrera_workloads.db \
    SCHEDULER_POLL_SECONDS=5 \
    PYTHONUNBUFFERED=1

EXPOSE 8005

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8005/health || exit 1

CMD ["python", "/app/app.py"]
