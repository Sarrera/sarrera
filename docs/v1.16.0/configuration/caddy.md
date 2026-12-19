# Caddy Reverse Proxy, Portal & Certificate Management

Caddy serves as the **single perimeter security shield and TLS entrypoint** for the entire Sarrera platform. Only Caddy exposes public ports (`80` and `443`) to the internet or corporate network. All backend containers remain securely isolated within private Docker bridge networks.

---

## 🖥️ The Sarrera Service Hub ("Pantalla de Caddy")

When navigating to the root URL (e.g. `https://localhost/` or `https://ai.company.com/`), Caddy serves the **Sarrera Central Gateway & Service Portal**:

```text
                                [ Internet / Corporate LAN ]
                                              │
                                              ▼ (Port 80 / 443 Only)
                             ┌───────────────────────────────────┐
                             │       ai-caddy (Caddy v2)         │
                             │  - Central TLS Termination        │
                             │  - HSTS & Security Headers        │
                             │  - Sarrera Service Hub Screen     │
                             └─────────────────┬─────────────────┘
                                               │
    ┌──────────────────┬───────────────────────┼───────────────────────┬──────────────────┐
    ▼                  ▼                       ▼                       ▼                  ▼
┌──────────────┐ ┌──────────────┐       ┌──────────────┐        ┌──────────────┐   ┌──────────────┐
│  Open WebUI  │ │ LiteLLM Gate │       │ Langfuse v2  │        │ Ollama Local │   │ MinIO S3     │
│  (Chat / SSO)│ │ (Admin & API)│       │ (SSO & Audit)│        │ (Inspector)  │   │ (Console)    │
│  :8080       │ │ :4000        │       │ :3000        │        │ :11434       │   │ :9001        │
└──────────────┘ └──────────────┘       └──────────────┘        └──────────────┘   └──────────────┘
```

The Central Portal is powered by a high-performance **Flutter Web Application** (compiled to static assets served by Caddy at `/`):
- **Executive KPI Dashboard**: Live tracking of pooled token spend, quota utilization percentages, active keys, and compute cluster health.
- **Subscription Tiers & Quota Governance**: Fine-grained sliders to dynamically adjust monthly budgets (EUR), RPM/TPM limits, and model whitelists for `tier-basic`, `tier-standard`, and `tier-premium`.
- **User Identity & Onboarding Directory**: Searchable developer directory, department attribution, user creation, and instant virtual API key generation with ready-to-paste VS Code Continue (`~/.continue/config.json`) configuration snippets.
- **Client Groups & Multi-Tenancy**: Management of corporate client organizations, pooled group spending caps, and member seat allocations.
- **Platform Services Quick-Launch**: Direct 1-click access to all 6 platform management consoles with automated SSO integration.
- **Telemetry & Spend Observability**: Real-time token consumption meters, cost chargeback leaderboards, and direct links to Langfuse v2 audit suites.
- **Compute Nodes & Dynamic Orchestration**: Live latency ping testing and dynamic registration of upstream Ollama / vLLM nodes persisted in PostgreSQL without container downtime.
- **TLS Certificate Management**: Reference configurations and interactive Caddyfile generator for Internal CA, Public ACME (Let's Encrypt / ZeroSSL), Corporate Wildcard PKI, and DNS-01 challenges.

### Building & Updating the Flutter Portal
The Flutter Web frontend source code lives in [`frontend/`](file:///Users/mario/repositorios/sarrera/frontend/). To recompile and redeploy to Caddy:
```bash
./scripts/build-portal.sh
```
This compiles the release web bundle and automatically reloads Caddy without downtime.

---

## 🔒 Certificate Management Examples

Caddy automates certificate lifecycles, OCSP stapling, and HTTP-to-HTTPS redirects. Depending on your deployment environment, choose one of the following configurations in [`config/Caddyfile`](file:///Users/mario/repositorios/sarrera/config/Caddyfile):

### Example 1: Automated Public ACME (Let's Encrypt / ZeroSSL)
For internet-facing production servers with a registered public domain (e.g., `ai.company.com`):

```caddy
ai.company.com {
    # Supply your admin email for expiration alerts and ACME registration
    tls admin@company.com

    # Modern TLS 1.3 / 1.2 with HSTS
    header {
        Strict-Transport-Security "max-age=31536000; includeSubDomains"
        X-Content-Type-Options "nosniff"
        X-Frame-Options "SAMEORIGIN"
    }

    # Microservice reverse proxies
    handle /v1/* { reverse_proxy litellm:4000 }
    handle /chat/* { reverse_proxy open-webui:8080 }
}
```
*Caddy automatically performs HTTP-01 or TLS-ALPN-01 challenges, provisions valid certificates, and handles renewals without manual intervention.*

---

### Example 2: Custom Enterprise Wildcard Certificate / PKI
For enterprise networks that mandate company-issued certificates signed by an internal corporate Root CA or commercial wildcard:

```caddy
*.ai.company.local, ai.company.local {
    # Specify the absolute paths to your mounted certificates
    tls /etc/caddy/certs/corporate-bundle.crt /etc/caddy/certs/corporate-private.key

    # Reverse proxy definitions...
}
```
*Mount the certificate files into the Caddy container via `docker-compose.yml`:*
```yaml
    volumes:
      - /path/on/host/certs:/etc/caddy/certs:ro
```

---

### Example 3: Internal Self-Signed CA (Default Development Mode)
For local testing or staging environments on `localhost` or private IPs:

```caddy
{$DOMAIN:localhost} {
    # Caddy initializes its own embedded Certificate Authority
    tls internal

    # ...
}
```

---

### Example 4: DNS-01 ACME Challenge (Private Intranets & Air-Gapped)
To issue publicly trusted Let's Encrypt certificates for internal intranet domains without opening port 80 to the internet:

```caddy
ai.internal.corp {
    tls {
        dns cloudflare {env.CLOUDFLARE_API_TOKEN}
    }
}
```

---

## 🌐 Centralized Routing Directory & RBAC Perimeter

> [!NOTE]
> **Updated in v1.6.0:** Every platform portal and subdomain is protected by Caddy `forward_auth auth:8002/auth/verify?portal=<id>&redirect=1` and unified Single Sign-On (`/auth/sso?portal=<id>` -> `/__sarrera_sso`). Unauthenticated requests are redirected to `/#/login` and users without the corresponding portal checked in their `allowed_portals` RBAC profile receive `403 — Acceso Restringido por RBAC` (`/auth/denied`).

| Portal ID | Service | Subdomain Route | Subpath / Launch Route | Internal Destination | Auth, RBAC & SSO Behavior |
| :--- | :--- | :--- | :--- | :--- | :--- |
| — | **Sarrera Governance Portal** | `https://localhost/` | `/` | Static Flutter Web (`/var/www/portal`) | Signed `sarrera_session` cookie (`ai-auth:8002`) |
| `chat` | **Open WebUI (Chat Portal)** | `https://chat.localhost/` | `/auth/sso?portal=chat` (`/chat*`) | `open-webui:8080` | `forward_auth` (`portal=chat`) + Trusted Header SSO (`X-User-Email`, `X-User-Name`, `X-User-Role`, `X-User-Groups`) |
| `litellm` | **LiteLLM Admin Console** | `https://gateway.localhost/ui` | `/auth/sso?portal=litellm` (`/admin/litellm/*`) | `litellm:4000` | `forward_auth` (`portal=litellm`) + SSO redirect to `/ui` |
| `langfuse` | **Langfuse Audit Suite** | `https://audit.localhost/` | `/auth/sso?portal=langfuse` (`/admin/audit*`) | `langfuse:3000` | `forward_auth` (`portal=langfuse`) + Automated NextAuth `/api/auth/callback/credentials` SSO Handshake |
| `ollama` | **Ollama Model Inspector** | `https://ollama.localhost/` | `/auth/sso?portal=ollama` (`/admin/ollama*`) | `ollama-local:11434` + `ollama-dashboard.html` | `forward_auth` (`portal=ollama`) + Content-Negotiated Web UI / API Proxy |
| `minio` | **MinIO S3 Storage Console** | `https://storage.localhost/` | `/auth/sso?portal=minio` (`/admin/storage*`) | `minio:9001` | `forward_auth` (`portal=minio`) + Automated `/api/v1/login` STS Cookie Handshake |
| `prometheus` | **Prometheus Metrics** | `https://prometheus.localhost/` | `/auth/sso?portal=prometheus` (`/admin/prometheus/*`) | `prometheus:9090` | `forward_auth` (`portal=prometheus`) + Lifecycle `/–/*` guard |
| `discovery` | **Node Discovery & Hosts** | — | `/auth/sso?portal=discovery` (`/admin/discovery/*`) | `discovery:8001` | `forward_auth` (`portal=discovery`) + Host/Model Inventory JSON |
| — | **OpenAI Inference Gateway** | `https://gateway.localhost/v1/*` | `/v1/*` | `litellm:4000/v1/*` | Virtual API Key (`sk-...`) |

---

## 🔑 Single Sign-On (SSO) & Per-Portal RBAC (`v1.6.0+`)

Caddy and `ai-auth` (`services/auth/app.py`) act as the unified identity gateway, RBAC policy enforcement point, and cross-subdomain SSO bridge for the entire platform:

### 1. Cross-Subdomain SSO Flow (`/auth/sso?portal=<id>` -> `/__sarrera_sso`)
Because browsers isolate cookies across `*.localhost` subdomains, launching any service from the Sarrera Portal routes through `/auth/sso?portal=<id>`:
1. **Session & RBAC Verification**: `ai-auth` validates the user's `sarrera_session` cookie and checks whether `<id>` is present in the user's effective `allowed_portals` (inheriting from their Client Group if not overridden at the user level).
2. **Signed Cross-Subdomain Ticket**: If authorized, `ai-auth` issues a short-lived signed `sarrera_sso` token and redirects the browser to `https://<subdomain>/__sarrera_sso?portal=<id>&sarrera_sso=<token>`.
3. **Subdomain Cookie & Native App Login**: `ai-auth` sets the `HttpOnly` `sarrera_session` cookie on the target subdomain so all subsequent requests pass Caddy `forward_auth`, and then executes the portal-specific SSO handshake:
   - **Open WebUI (`chat`)**: Redirects to `/`, where Caddy's `forward_auth` strips any client-supplied headers and injects `X-User-Email`, `X-User-Name`, `X-User-Role`, and `X-User-Groups`.
   - **Langfuse v2 (`langfuse`)**: Serves an auto-submitting SSO handshake page that fetches `/api/auth/csrf`, posts credentials to `/api/auth/callback/credentials`, establishes the `__Secure-next-auth.session-token` cookie, and redirects into `/project/proj_sarrera_default`.
   - **MinIO Console (`minio`)**: Performs an automatic `POST /api/v1/login` STS session handshake and redirects into the S3 object browser.
   - **LiteLLM (`litellm`)**, **Prometheus (`prometheus`)**, **Ollama (`ollama`)**, and **Discovery (`discovery`)**: Redirects directly into the target console with the verified subdomain session cookie.

```mermaid
sequenceDiagram
    autonumber
    actor User as Authenticated User (Portal)
    participant Caddy as Caddy Reverse Proxy
    participant Auth as ai-auth (:8002)
    participant Target as Target Portal (Open WebUI / Langfuse / MinIO)

    User->>Caddy: Click Portal Card (/auth/sso?portal=langfuse)
    Caddy->>Auth: GET /auth/sso?portal=langfuse
    Auth->>Auth: Verify sarrera_session + Check "langfuse" in allowed_portals (RBAC)
    Auth-->>User: 302 Redirect -> https://audit.<domain>/__sarrera_sso?portal=langfuse&sarrera_sso=<ticket>
    User->>Caddy: GET /__sarrera_sso (on audit.<domain>)
    Caddy->>Auth: Proxy /__sarrera_sso
    Auth-->>User: Set-Cookie: sarrera_session (on audit.<domain>) + Execute NextAuth / STS Handshake
    User->>Caddy: GET /project/proj_sarrera_default
    Caddy->>Auth: forward_auth /auth/verify?portal=langfuse&redirect=1
    Auth-->>Caddy: 200 OK (RBAC Authorized)
    Caddy->>Target: Proxy authenticated request
```

---

## 🦙 Ollama Model Engine Inspector (`https://ollama.localhost/`)

Sarrera integrates a local Ollama compute node (`ai-ollama-local`) directly into the perimeter proxy routing. To provide administrators and developers with instant visibility into local weights without needing terminal access, Caddy implements **content-negotiated browser routing**:

### Dual-Mode Routing Architecture
In [`config/Caddyfile`](file:///Users/mario/repositorios/sarrera/config/Caddyfile):

```caddy
ollama.{$DOMAIN:localhost} {
    import security_headers
    tls internal

    # 1. Browser traffic: Serve interactive model inspector
    @browser {
        header Accept *text/html*
        path /
    }
    handle @browser {
        root * /var/www/portal/assets
        rewrite * /ollama-dashboard.html
        file_server
    }

    # 2. Subpath assets fallback
    handle /admin/ollama/* {
        root * /var/www/portal/assets
        rewrite * /ollama-dashboard.html
        file_server
    }

    # 3. Direct API traffic: Proxy to Ollama container
    handle {
        reverse_proxy ollama-local:11434
    }
}
```

### Inspector Capabilities
When opened in a web browser (`https://ollama.localhost/` or from the Sarrera Portal Platform Services menu):
- **Live Model Discovery**: Queries the internal `/api/tags` endpoint and dynamically renders interactive cards for all pulled model weights (e.g. `deepseek-r1:14b`, `qwen2.5-coder:32b`, `qwen2.5-coder:7b`, `qwen2.5-coder:0.5b`).
- **GGUF Parameter & Quantization Inspection**: Displays the parameter size (e.g., `14.8B`, `32.5B`), quantization format (`Q4_K_M`), model family (`qwen2`), and exact disk footprint.
- **1-Click CLI Snippets**: Provides copy-to-clipboard commands (`ollama run <model>`) for rapid terminal interaction.
- **REST Endpoints Guide**: Documents the active `/api/tags`, `/api/generate`, `/api/chat`, and OpenAI-compatible `/v1/chat/completions` routes.

---

## 🛡️ Perimeter Isolation Guarantee

In [`docker-compose.yml`](file:///Users/mario/repositorios/sarrera/docker-compose.yml):
- Only `caddy` binds to `0.0.0.0:80` and `0.0.0.0:443`.
- Internal services (`litellm`, `langfuse`, `open-webui`, `minio`, `ollama-local`, `postgres`) are either attached exclusively to the private Docker bridge network (`ai-backend`) or bound only to the local loopback interface (`127.0.0.1`).
- Outside network scanners, unauthorized clients, or internet traffic cannot reach internal databases or admin consoles directly. Everything is forced through Caddy's authentication, TLS termination, and security headers.
