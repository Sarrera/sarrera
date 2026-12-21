# 3-Layer Governance Policies & Service Accounts (M2M)

> [!NOTE] **Available since v1.16.0.**

## 1. 3-Layer Governance Policies (`Rules / Defaults / Imposed Assets`)

Inspired by NVIDIA Run:ai's workload policies, Sarrera enforces three distinct layers across **Open WebUI, IDE extensions, cURL, and the Sovereign Agent Substrate** (`/guardrails?tab=policies`):

1. **Rules (hard constraints — cannot be overridden)**
   - `max_tokens_cap`, `max_temperature`, `max_agent_steps` (merged by lowest/strictest value)
   - `forbidden_models` (merged by union)
   - `allowed_pools` (merged by intersection)
2. **Defaults (modifiable suggestions)**
   - `default_model` (applied when omitted or `auto`), `default_temperature`, `default_max_tokens` (most-specific scope wins)
3. **Imposed Assets (automatically injected)**
   - `imposed_system_prompt` (concatenated and prepended to `messages`)
   - `imposed_mcp_connectors` (union)
   - `imposed_dlp_preset` (strictest preset wins)

Scopes evaluate in order: **`global` → `group:<id>` → `tier:<id>` → `user:<id>`**.

```bash
# Create a group-scoped policy
curl -sk -X POST https://sarrera.local/admin/discovery/policies \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Finance Strict Governance",
    "scope": "group:finance",
    "enabled": true,
    "rules": {"max_tokens_cap": 2048, "max_temperature": 0.4, "forbidden_models": ["llama3:70b"], "max_agent_steps": 6},
    "defaults": {"default_model": "basic-coder", "default_temperature": 0.2},
    "imposed_assets": {"imposed_system_prompt": "Always follow EU DORA/RGPD guidelines.", "imposed_dlp_preset": "strict_eu"}
  }'

# Dry-run effective policy evaluation
curl -sk -X POST https://sarrera.local/admin/discovery/policies/evaluate \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"user_id":"alice","group_ids":["finance"],"tier_id":"tier-standard"}'
```

## 2. Machine-to-Machine Service Accounts

Managed under **Users & Keys → Service Accounts** (`/users?tab=service_accounts`), Service Accounts separate automated identities (CI/CD, monitoring bots, `sarrera-mcp-server`) from human accounts:

- No TOTP MFA prompt.
- Tokens use prefix `sarrera_sa_` and are stored **only as SHA-256 hashes** on disk.
- Plaintext token is returned **once** upon creation or rotation.
- Role presets:
  - `readonly`: `read:cluster`, `read:quotas`, `read:telemetry`, `read:reports`, `mcp:read`
  - `operator`: readonly + `write:nodes`, `write:notifications`, `write:reports`, `mcp:write`
  - `admin`: all scopes including `write:policies`

```bash
# Create a read-only Service Account for MCP
curl -sk -X POST https://sarrera.local/auth/service-accounts \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"name":"mcp-sre-bot","role":"readonly","expires_in_days":90}'

# Rotate secret
curl -sk -X POST https://sarrera.local/auth/service-accounts/rotate \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"id":"sa_<ID>"}'
```
