FROM python:3.12-alpine

LABEL org.opencontainers.image.title="Sarrera Auth Service" \
      org.opencontainers.image.description="Session, SSO, and TOTP MFA service for Sarrera AI Gateway" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.13.0"

WORKDIR /app

COPY app.py /app/app.py

ENV PORT=8002 \
    PYTHONUNBUFFERED=1

EXPOSE 8002

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8002/health || exit 1

CMD ["python", "/app/app.py"]
