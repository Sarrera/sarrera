FROM python:3.12-alpine

LABEL org.opencontainers.image.title="Sarrera Discovery Service" \
      org.opencontainers.image.description="Dynamic Prometheus HTTP Service Discovery and Ollama Node Probe for Sarrera" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.16.1"

WORKDIR /app

COPY *.py /app/

ENV PORT=8001 \
    PYTHONUNBUFFERED=1

EXPOSE 8001

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8001/health || exit 1

CMD ["python", "/app/app.py"]
