FROM python:3.12-alpine

LABEL org.opencontainers.image.title="Sarrera Agent Substrate Service" \
      org.opencontainers.image.description="Durable Agent Runtime, Effect Journal, Human Approvals & Versioned Artifacts for Sarrera" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.17.0"

RUN adduser -D -u 10001 sarrera && mkdir -p /data && chown -R sarrera:sarrera /data

WORKDIR /app

COPY document_intel.py /app/document_intel.py
COPY sandbox_runner.py /app/sandbox_runner.py
COPY substrate_engine.py /app/substrate_engine.py
COPY app.py /app/app.py
RUN chown -R sarrera:sarrera /app

USER sarrera

ENV PORT=8003 \
    AGENTS_DB_PATH=/data/sarrera_agents.db \
    PYTHONUNBUFFERED=1

EXPOSE 8003

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8003/health || exit 1

CMD ["python", "/app/app.py"]
