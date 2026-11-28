# Open WebUI Portal & Active Directory Integration

Sarrera includes **Open WebUI** as the primary interactive chat interface for browser-based access, document question-answering (RAG), and non-developer team members.

---

## 1. Accessing Open WebUI with Single Sign-On & RBAC (`v1.6.0+`)

> [!NOTE]
> **Updated in v1.6.0:** Access to Open WebUI (`chat.<domain>` and `/chat*`) requires a valid Sarrera session and the `chat` portal permission enabled in the user's or group's `allowed_portals` RBAC profile.

- **Via Sarrera SSO Launcher**: Click **Open WebUI Chat** in the Sarrera Portal or Developer Workspace (`/auth/sso?portal=chat`).
- **Via Subdomain (HTTPS)**: `https://chat.localhost/` (or `https://chat.<domain>/`)

When a user with the `chat` RBAC permission opens Open WebUI, Caddy's `forward_auth` (`auth:8002/auth/verify?portal=chat&redirect=1`) validates their signed `sarrera_session` cookie and injects verified identity headers (`X-User-Email`, `X-User-Name`, `X-User-Role`, `X-User-Groups`), signing the user into Open WebUI automatically without a second login prompt.

---

## 2. Model Discovery

Open WebUI communicates directly with LiteLLM over the internal Docker network (`http://litellm:4000/v1`).
- Models registered in LiteLLM (`basic-coder`, `premium-coder`, `premium-reasoning`) automatically appear in the top model selection dropdown.
- System prompts, temperature, top-p, and context length can be tuned per chat session.

---

## 3. Active Directory / LDAP Integration

Open WebUI supports native LDAP and Active Directory authentication, allowing employees to sign in with their existing enterprise credentials without managing local accounts.

### Configuring LDAP in `.env`

To enable Active Directory, configure the LDAP variables in your `.env` file:

```bash
# Enable LDAP authentication
ENABLE_LDAP=true

# Hostname or IP of your Active Directory Domain Controller
LDAP_SERVER_HOST=ldap://dc.company.local
LDAP_SERVER_PORT=389

# Base DN where user accounts reside
LDAP_BASE_DN=DC=company,DC=local
LDAP_USER_DN=CN=Users,DC=company,DC=local

# Attribute used for username matching in Active Directory
LDAP_SEARCH_FILTER=(sAMAccountName={username})
```

After modifying `.env`, restart the Open WebUI container:
```bash
docker compose up -d open-webui
```

### Role Mapping
Inside the Open WebUI Admin Panel (**Admin Panel** -> **Settings** -> **Users**):
- You can designate default roles (`User` or `Admin`) assigned to newly authenticated LDAP accounts.
- You can restrict chat access to specific security groups within Active Directory.
