# Multi-Factor Authentication (TOTP / QR)

> [!NOTE]
> **Available since v1.3.0.**

Sarrera users can enable **time-based one-time passwords (TOTP, RFC 6238)** compatible with Google Authenticator, Microsoft Authenticator, Authy, 1Password, Bitwarden, etc.

---

## Enabling MFA for a user

> [!NOTE]
> **Updated in v1.5.0:** The **Configure User** dialog features a permanent, clearly labeled **MFA Switch (`MFA ACTIVADO` / `MFA DESACTIVADO`)** that remains visible at all times independent of password settings, allowing administrators to toggle MFA on/off, display the QR code, or regenerate the Base32 secret in one click.

1. **From the User Configuration Dialog (`Users & Groups` -> `Configurar Usuario`)**:
   - Locate the **Autenticación Multifactor (MFA / 2FA Google Authenticator)** card.
   - Toggle the permanent `Switch` to activate or deactivate MFA for the user.
   - Click **Ver QR / Configurar App** (or **Regenerar Secreto QR**) to scan the QR code with Google Authenticator, Authy, or 1Password.
2. **From the Self-Service Account Security Dialog (`Seguridad de Cuenta / MFA`)**:
   - Any signed-in administrator or developer can click the **MFA Activo / Activar MFA (2FA)** button in the top bar to configure or rotate their own TOTP 2FA QR code and change their password.

---

## Technical details

| Parameter | Value |
| :--- | :--- |
| Algorithm | HMAC-SHA1 |
| Digits | 6 |
| Period | 30 s |
| Secret encoding | Base32 |
| URI | `otpauth://totp/Sarrera:<user>?secret=<KEY>&issuer=Sarrera&algorithm=SHA1&digits=6&period=30` |
| Implementation | [`services/auth/app.py`](https://github.com/Sarrera/sarrera/blob/main/services/auth/app.py) & [`totp_service.dart`](https://github.com/Sarrera/sarrera/blob/main/frontend/lib/core/services/totp_service.dart) |

**Persistence:** stored in `services/auth` user credentials store and synchronized as `mfa_enabled` and `mfa_secret` in the user's `metadata` via LiteLLM `POST /user/update` (table `LiteLLM_UserTable` in PostgreSQL).

> [!WARNING]
> Restrict access to PostgreSQL and the LiteLLM master key accordingly, and include the database in your backups so MFA enrolments survive restores.
