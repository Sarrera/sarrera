FROM python:3.12-alpine

LABEL org.opencontainers.image.title="Sarrera Discovery Service" \
      org.opencontainers.image.description="Dynamic Prometheus HTTP Service Discovery and Ollama Node Probe for Sarrera" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.10.0"

WORKDIR /app

COPY app.py /app/app.py
COPY guardrails_engine.py /app/guardrails_engine.py
COPY router_engine.py /app/router_engine.py

ENV PORT=8001 \
    PYTHONUNBUFFERED=1

EXPOSE 8001

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8001/health || exit 1

CMD ["python", "/app/app.py"]
