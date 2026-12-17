# Guardrails & Prompt DLP Engine

> [!NOTE]
> **Available since v1.9.0.**

Sarrera includes an integrated, pre-inference **Guardrails & Data Loss Prevention (DLP)** engine (`services/discovery/guardrails_engine.py`) that inspects every prompt sent from **IDEs** (VS Code Continue, Cline, Roo Code, REST clients) and **Open WebUI** before it reaches LiteLLM, Ollama, or Langfuse.

Because filtering occurs **at the edge before inference**, blocked or anonymized personal data (DNI/NIE, IBAN, credentials, secrets) **never reaches the LLM nor gets stored in Langfuse traces or MinIO logs**, supporting compliance with **RGPD Art. 32**, **LOPDGDD**, **ENS**, **NIS2**, **DORA**, **PCI-DSS**, and **OWASP Top 10 for LLM Applications (2025)**.

---

## 1. Policy Precedence Hierarchy (`Global > User > Group`)

Sarrera evaluates policies deterministically in strict precedence order:

```text
Is Global Policy ACTIVE (`global_policy.enabled == true`)?
 ├── YES ──▶ Enforce ONLY the Global Policy (User and Group policies are ignored)
 └── NO  ──▶ Delegated Mode:
              1. Does the User have an active policy?  ──▶ Enforce User Policy
              2. Else, does any of their Groups have an active policy?
                 ──▶ Enforce Group Policy (if multiple active groups, merge with
                     most-restrictive precedence: block > redact > audit)
              3. Otherwise                             ──▶ Pass-through (no filtering)
```

- When **Global Policy** is enabled, individual User and Group policies remain editable in the portal (`Guardrails & DLP` -> `Grupos y Usuarios`) with a clear `ANULADA POR GLOBAL` badge so administrators can pre-configure them without accidentally weakening corporate enforcement.
- Identity (`user_id`, `user_email`, `groups`) is resolved automatically from LiteLLM Virtual API Keys (`/key/info` + `/user/info`) and Sarrera SSO headers (`X-User-Email`, `X-User-Groups`).

---

## 2. Enforcement Actions

Each policy defines a `default_action` and optional per-rule overrides:

| Action | HTTP / Stream Behavior | Use Case |
| :--- | :--- | :--- |
| **`block`** | Rejects the request immediately with HTTP `400` (`guardrails_violation` / `sarrera_guardrails_blocked`) and a configurable explanation message. Zero tokens or GPU slots consumed. | Strict RGPD / secret leakage prevention. |
| **`redact`** | Masks detected sensitive spans in-place (`[REDACTED:ES_DNI_NIE]`, `[REDACTED:FIN_IBAN]`, etc.) across `messages`, `prompt`, and `input` before forwarding to LiteLLM. Optionally streams a subtle notice banner. | Uninterrupted developer workflow with automatic PII scrubbing. |
| **`audit`** | Allows the prompt through while recording a safe masked preview (`****5678Z`) in the Guardrails incident log and Sarrera's SHA-256 SIEM chain. | Dry-run rollout and monitoring. |

---

## 3. Built-in Detector Catalog (23 Detectors — Spain/EU + Cloudflare DLP & AI Gateway)

To avoid false positives in source code, numeric identifiers use **mathematical checksum verification**. Sarrera also incorporates **Cloudflare Zero Trust DLP Predefined Profiles** (National IDs, Financial, Credentials & Secrets, Health/HIPAA) and **Cloudflare AI Gateway Guardrails** (Prompt Guard `P1` + Llama Guard `S1–S14` taxonomy):

| Category | Rule ID | Detection & Validation |
| :--- | :--- | :--- |
| **PII España / UE (Cloudflare National IDs)** | `es_dni_nie`, `es_cif`, `es_nss` | Spanish DNI/NIF & NIE (modulo-23 check letter), CIF (control digit/letter), and Social Security Number (NSS, mod-97). |
| **PII Internacional & Salud (Cloudflare DLP)** | `cf_eu_us_national_id`, `cf_health_phi`, `pii_email`, `pii_phone` | US SSN (`XXX-XX-XXXX`), EU/ES passports, medical records / PHI (`CIP`, `HC`, ICD-10, diagnoses — HIPAA / RGPD Art. 9), emails (allowlist-aware), and Spanish/E.164 phone numbers. |
| **Financial (Cloudflare Financial / PCI-DSS)** | `fin_iban`, `fin_credit_card`, `cf_swift_bic` | Spanish (`ESxx`) & SEPA IBAN (**ISO 7064 MOD-97**), Visa/Mastercard/Amex/Discover (**Luhn**), and SWIFT/BIC / ABA routing codes. |
| **Code Secrets (Cloudflare Secrets / OWASP LLM02)** | `secret_cloud_api_keys`, `secret_private_keys`, `secret_jwt_bearer`, `secret_db_uri` | AWS (`AKIA`/`ASIA`), Azure SAS/Storage, GCP (`AIza`), Cloudflare API tokens, GitHub (`ghp_`/`github_pat_`), GitLab, Slack, Stripe, OpenAI/Anthropic (`sk-`), PEM/SSH private keys, JWT/Bearer tokens, and database URIs with embedded passwords. |
| **Corporate & IP (Cloudflare S8)** | `infra_private_ip`, `corp_confidential_markers`, `corp_sql_dump`, `cf_s8_intellectual_property` | Internal RFC 1918 IPs/domains, confidentiality headers, production `INSERT INTO` SQL dumps, and Cloudflare S8 license/DRM bypass & proprietary IP markers. |
| **Cloudflare AI Guardrails (`P1` / `S1–S14`)** | `sec_prompt_injection`, `sec_obfuscation`, `cf_safety_harmful`, `cf_s6_specialized_advice` | Cloudflare **P1** Prompt Injection/Jailbreak (EN & ES), **S14** Code Interpreter Abuse/reverse shells/destructive shell commands & Unicode smuggling, **S1–S11** malware/phishing/DDoS/harmful content, and **S6** regulated medical/legal/financial advice. |
| **Limits & Interactive Rule Editor** | `limit_prompt_size`, `custom_keywords`, `custom_regex` | Max character cap (`Denial of Wallet` / Large Code Dump), per-rule fine-tuning (`min_matches` threshold, extra regex/keywords, per-rule exceptions, custom redaction tags), full CRUD Custom Rule Editor with live tester, **4 one-click Cloudflare Preset Profiles**, and **JSON Import/Export**. |

---

## 4. SIEM SHA-256 Integration & Modular Extraction

- **Tamper-Evident SIEM Logging**: Every `block`, `redact`, or `audit` event is forwarded asynchronously to `POST /auth/compliance/internal-event` on `ai-auth` and appended to the **SHA-256 hash-chained `CEF:0` audit log** — storing **only masked previews** (`12****78Z`) and never raw PII.
- **Zero-Bypass Coverage**: Both Caddy (`/v1/chat/completions`, `/v1/completions`, `/v1/embeddings`, `/v1/responses`) and `open-webui` (`OPENAI_API_BASE_URL=http://discovery:8001/v1`) route through the Guardrails Gatekeeper.
- **Ready for Standalone Scaling**: The engine is isolated in `services/discovery/guardrails_engine.py` and supports an optional `GUARDRAILS_URL` / `external_guardrails_url` hook to offload scanning to a dedicated `ai-guardrails` container if heavy ML/NLP scanners (such as Microsoft Presidio or ProtectAI LLM Guard) are added later.

---

## 5. REST API Reference (`/admin/discovery/guardrails/*`)

All administrative endpoints are protected by Caddy `forward_auth` (`ai-auth` RBAC):

- `GET /admin/discovery/guardrails/status` — Live snapshot (precedence mode, catalog, config, KPI counters, recent incident history).
- `POST /admin/discovery/guardrails/config` — Update Global Policy and engine configuration.
- `POST /admin/discovery/guardrails/policy/group` / `.../delete` — Create, update, or delete a Group policy.
- `POST /admin/discovery/guardrails/policy/user` / `.../delete` — Create, update, or delete a User policy.
- `POST /admin/discovery/guardrails/test` — Live DLP Playground evaluation with simulated `user_id`, `groups`, `model`, and `prompt`.
- `POST /admin/discovery/guardrails/clear` — Clear incident history and optionally reset KPI counters.
