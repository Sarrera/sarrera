FROM python:3.12-slim

LABEL org.opencontainers.image.title="Sarrera MCP Server" \
      org.opencontainers.image.description="Read-only-by-default MCP Server exposing Sarrera Control Plane & SRE skills" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.16.0"

RUN groupadd -r sarrera && useradd -r -g sarrera -d /app -s /sbin/nologin sarrera

WORKDIR /app
COPY server.py /app/server.py
RUN chown -R sarrera:sarrera /app

USER sarrera

ENV SARRERA_MCP_TRANSPORT=http \
    SARRERA_MCP_LISTEN_PORT=8004 \
    SARRERA_ALLOW_WRITE_TOOLS=false \
    PYTHONUNBUFFERED=1

EXPOSE 8004

HEALTHCHECK --interval=15s --timeout=3s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8004/health', timeout=2)" || exit 1

CMD ["python", "/app/server.py", "--transport", "http", "--listen-port", "8004"]
