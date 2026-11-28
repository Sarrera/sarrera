FROM caddy:2-alpine

LABEL org.opencontainers.image.title="Sarrera Edge Portal & Reverse Proxy" \
      org.opencontainers.image.description="Caddy Edge TLS Reverse Proxy + Compiled Flutter Web Governance Portal for Sarrera" \
      org.opencontainers.image.vendor="CloudResources" \
      org.opencontainers.image.version="1.4.0"

COPY config/Caddyfile /etc/caddy/Caddyfile
COPY config/portal /var/www/portal
COPY docs /var/www/docs
COPY assets /var/www/assets

EXPOSE 80 443
