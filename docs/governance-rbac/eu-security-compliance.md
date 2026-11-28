# Marco de Ciberseguridad y Cumplimiento Normativo Europeo (NIS2 · DORA · CRA · RGPD · ENS · ISO 27001)

> [!NOTE] **Available since v1.8.0.** Sarrera incorpora un motor técnico de cumplimiento normativo europeo en tiempo real, cadena de auditoría SIEM criptográfica (`SHA-256` / `CEF:0`), generación dinámica de `SBOM CycloneDX 1.5`, flujo de notificación de incidentes `24h/72h` (NIS2 Art. 23 / DORA Art. 19) y automatización de copias inmutables cifradas `3-2-1` (`AES-256-CBC`).

---

## 1. Marcos Normativos Europeos Obligatorios

Sarrera garantiza técnicamente y documenta el cumplimiento de los cinco reglamentos y directivas troncales de ciberseguridad de la Unión Europea:

### 1.1 Directiva NIS2 (Directiva UE 2022/2555)
Aplicable a entidades esenciales e importantes (energía, transporte, banca, salud, infraestructuras digitales, proveedores cloud/IA).
- **Análisis de riesgos y seguridad de sistemas (Art. 21.2.a)**: Control de capacidad en tiempo real (`/qos/status`), aislamiento por Tiers (`tier-enterprise`, `tier-pro`, `tier-standard`) y políticas deterministas frente a saturación o denegación de servicio (`queue_notify`, `overflow_fallback`, `queue_silent`, `fast_reject_429`).
- **Gestión y notificación estricta de incidentes en 24h y 72h (Art. 23)**: Endpoint `POST /auth/compliance/incident` y consola visual en el portal que registran incidentes significativos con sellado criptográfico y cálculo automático de los plazos legales:
  - **Alerta Temprana (`+24 horas`)** ante CCN-CERT / INCIBE-CERT / CSIRT nacional.
  - **Notificación Completa (`+72 horas`)** con vectores de ataque, severidad y trazas forenses.
  - **Informe Final (`+30 días`)** tras la mitigación.
- **Continuidad de negocio, copias de seguridad aisladas y gestión de crisis (Art. 21.2.c)**: Script automatizado [`scripts/backup-drp.sh`](file:///Users/mario/repositorios/sarrera/scripts/backup-drp.sh) bajo estrategia **3-2-1** con manifiesto `SHA256SUMS` y cifrado `AES-256-CBC` (`PBKDF2 100.000 iteraciones`), junto a conmutación por error (*failover*) automática entre nodos de inferencia.
- **Seguridad en la cadena de suministro (Art. 21.2.d)**: Inventario `SBOM CycloneDX 1.5` en vivo (`GET /auth/compliance/sbom`) con *Package URLs (`purl`)* verificables de todos los microservicios y bases de datos.
- **Higiene cibernética y autenticación multifactor (Art. 21.2.j)**: MFA `RFC 6238 TOTP`, hashing `PBKDF2-HMAC-SHA256` (200.000 iteraciones) y bloqueo automático ante fuerza bruta.

### 1.2 DORA — Digital Operational Resilience Act (Reglamento UE 2022/2554)
Marco específico para el sector financiero y proveedores críticos de TIC:
- **Monitoreo continuo de capacidad y resiliencia TIC (Art. 11)**: Sondeo continuo cada 15s de nodos GPU/NPU, colas de prioridad con prevención de inanición (*anti-starvation*) y degradación controlada.
- **Pruebas avanzadas de resiliencia basadas en amenazas — TLPT / Red Teaming (Art. 26)**: Simulador integrado de estrés de capacidad (`POST /qos/simulate`) y registro de pruebas de intrusión y resiliencia en la cadena SIEM.
- **Gestión de riesgos de terceros TIC (Art. 28)**: Soberanía de ejecución 100% On-Premise / Privada sin dependencia obligatoria de APIs cloud extracomunitarias.

### 1.3 CRA — Cyber Resilience Act (Reglamento UE 2024/2847)
Regula los productos con elementos digitales comercializados u operados en la UE:
- **Seguridad por diseño y por defecto (Anexo I Parte I)**: Arranque *fail-closed* en [`services/auth/app.py`](file:///Users/mario/repositorios/sarrera/services/auth/app.py) (`check_config()` aborta el inicio si `SESSION_SECRET` tiene menos de 32 bytes o usa valores por defecto inseguros).
- **Gestión de vulnerabilidades y SBOM (Anexo I Parte II)**: Generación nativa de **SBOM en formato estándar CycloneDX 1.5 JSON** (`GET /auth/compliance/sbom`) e historial trazable de versiones mediante [`scripts/bump-version.sh`](file:///Users/mario/repositorios/sarrera/scripts/bump-version.sh).

### 1.4 RGPD — Reglamento General de Protección de Datos (Art. 32 y Art. 33)
- **Cifrado en tránsito y en reposo (Art. 32.1.a)**: TLS 1.3 en [`config/Caddyfile`](file:///Users/mario/repositorios/sarrera/config/Caddyfile) con HSTS de 2 años (`max-age=63072000; includeSubDomains; preload`) y backups cifrados con `AES-256-CBC`.
- **Seudonimización y minimización**: Atribución contable y de auditoría por `team_id` y `sub` sin exponer credenciales en texto claro en las trazas de observabilidad.
- **Soberanía del dato**: Inferencia LLM local en tus propios nodos (`Ollama` / `vLLM`) sin transferencia internacional de datos personales fuera del Espacio Económico Europeo (EEE).

### 1.5 Esquema EUCS (ENISA European Cybersecurity Certification Scheme for Cloud Services)
- Alineado con el nivel de aseguramiento **Alto (EUCS-High)**: localización garantizada en territorio europeo, aislamiento de red interna de contenedores y control criptográfico exclusivo por parte del cliente.

---

## 2. Capas y Sistemas Técnicos de Implementación Obligatoria

| Capa / Sistema | Componentes Técnicos Implementados en Sarrera | Finalidad y Requisito Normativo UE |
| :--- | :--- | :--- |
| **1. Identidad y Accesos (IAM / PAM / RBAC)** | • **MFA/2FA TOTP** (`RFC 6238`) resistente a replay.<br>• **PAM (Privileged Access Management)** con matriz granular `allowed_portals` (`admin`, `webui`, `litellm`, `langfuse`, `prometheus`, `minio`).<br>• **RBAC** federado con Active Directory / OpenLDAP.<br>• Sesiones `HMAC-SHA256` con cookies `HttpOnly; Secure; SameSite=Lax`. | Control estricto de accesos administrativos y principio de mínimo privilegio (**NIS2 Art. 21.2.i, ISO 27001 A.5.15 / A.8.5, ENS `[op.acc.6]`**). |
| **2. Protección del Dato** | • **TLS 1.3** estricto en perímetro Caddy con `HSTS Preload`.<br>• **AES-256-CBC (PBKDF2 100k iter)** para snapshots y backups en reposo.<br>• Hashing de contraseñas con **PBKDF2-HMAC-SHA256 (200k iter)** y comparación en tiempo constante (`hmac.compare_digest`). | Confidencialidad e integridad en tránsito y en reposo frente a fugas o interceptación (**RGPD Art. 32, NIS2 Art. 21.2.h, ENS `[mp.info.3]`**). |
| **3. Detección y Respuesta (SIEM / SOC 24/7)** | • **SIEM Export en formato estándar `CEF:0`** (ArcSight / Wazuh / QRadar / Sentinel).<br>• **Cadena criptográfica inmutable `SHA-256`** (`prev_hash -> entry_hash`) verificada en tiempo real (`GET /auth/compliance/audit-log`).<br>• Motor de expedientes forenses **NIS2 24h / 72h** (`POST /auth/compliance/incident`). | Detección temprana, no repudio y trazabilidad forense en plazos legales (**NIS2 Art. 23, DORA Art. 17–19, ENS `[op.exp.8]`**). |
| **4. Segmentación de Red (ZTNA Zero-Trust)** | • **Microsegmentación perimetral** mediante `forward_auth` de Caddy hacia `ai-auth:8002/auth/verify` en cada petición HTTP.<br>• Cabeceras de aislamiento `CSP`, `X-Frame-Options: SAMEORIGIN`, `X-Content-Type-Options: nosniff`, `Permissions-Policy`. | Contención del movimiento lateral ante compromisos de red (**NIS2 Art. 21.2.e, ISO 27001 A.8.20 / A.8.22, ENS `[mp.com.2]`**). |
| **5. Continuidad y Backup (DRP 3-2-1)** | • Script [`scripts/backup-drp.sh`](file:///Users/mario/repositorios/sarrera/scripts/backup-drp.sh) para volcado atómico de PostgreSQL (`litellm`, `langfuse`) y configuraciones.<br>• Manifiesto de integridad `SHA256SUMS` e inmutabilidad cifrada `AES-256`.<br>• Alta disponibilidad de inferencia multi-nodo y colas QoS por Tier. | Recuperación rápida ante ataques de ransomware y disrupciones operativas (**NIS2 Art. 21.2.c, DORA Art. 11–12, ENS `[op.cont.2]`**). |
| **6. Gestión de Vulnerabilidades y SBOM** | • Generador dinámico **CycloneDX 1.5 SBOM** (`GET /auth/compliance/sbom`).<br>• Contenedores con imágenes base fijadas y etiquetas OCI (`org.opencontainers.image.version`).<br>• Gobernanza SemVer automatizada. | Cumplimiento con la **Cyber Resilience Act (CRA)** y auditorías de código y cadena de suministro (**ISO 27001 A.8.8 / A.8.28**). |

---

## 3. Estándares y Marcos de Certificación Aplicables

### 3.1 ISO/IEC 27001:2022 & ISO/IEC 27002:2022 (SGSI)
 correspondencia directa con el Anexo A de controles de ISO/IEC 27001:2022:
- **A.5.15 & A.5.18 (Control de acceso y derechos de acceso)**: Implementado en el motor RBAC/PAM de `services/auth/app.py` y sincronización LDAP/AD.
- **A.8.5 (Autenticación segura)**: MFA TOTP (`RFC 6238`), bloqueo por IP/identificador y tokens firmados con `HMAC-SHA256`.
- **A.8.13 (Copias de seguridad de la información)**: Respaldo automatizado 3-2-1 con verificación criptográfica `SHA256SUMS`.
- **A.8.15 (Registro de eventos / Logging)**: Cadena de bloques de logs `SHA-256` en formato `CEF:0`.
- **A.8.24 (Uso de criptografía)**: `TLS 1.3`, `AES-256-CBC` y `PBKDF2-HMAC-SHA256`.

### 3.2 Esquema Nacional de Seguridad (ENS — Real Decreto 311/2022, España)
Sarrera está diseñado para superar auditorías de **Categoría ALTA** del ENS para Administraciones Públicas y sus proveedores tecnológicos:
- **Marco Operacional (`op`)**: `[op.acc.1]` Identificación, `[op.acc.5]` Mecanismo de autenticación, `[op.acc.6]` Acceso local/remoto con MFA, `[op.exp.8]` Registro de la actividad de los usuarios y protección de los registros, `[op.cont.2]` Plan de continuidad.
- **Medidas de Protección (`mp`)**: `[mp.com.1]` Perímetro seguro, `[mp.com.2]` Protección de la confidencialidad (TLS 1.3), `[mp.info.3]` Cifrado de la información, `[mp.s.2]` Protección de servicios y aplicaciones web.

### 3.3 Publicaciones Técnicas de ENISA
Alineado con la *ENISA Technical Implementation Guidance on Cybersecurity Risk Management Measures (NIS2)* para la evaluación continua de riesgos, políticas de criptografía y gestión de incidentes.

---

## 4. API de Auditoría y Cumplimiento en Vivo

Todos los controles pueden verificarse programáticamente o desde el portal de administración (**Security & EU Compliance** en `/#/certificates`):

| Endpoint | Método | Descripción |
| :--- | :--- | :--- |
| `/auth/compliance/status` | `GET` | Devuelve el informe completo de postura normativa UE (NIS2, DORA, CRA, RGPD, EUCS), las 8 políticas activas/desactivadas, las 6 capas de control técnico y el mapeo ISO 27001 / ENS. |
| `/auth/compliance/policies` | `GET / POST` | Consulta o activa/desactiva en caliente cualquiera de las 8 políticas de seguridad (`enforce_ztna_rbac`, `enforce_bruteforce_lockout`, `enforce_mfa_admin_policy`, `enforce_siem_hash_chain`, `enforce_gdpr_pseudonymization`, `enforce_dora_qos_resilience`, `enforce_cra_sbom_exposure`, `enforce_drp_immutable_backup`). |
| `/auth/compliance/report.md` | `GET` | Genera y descarga el **Informe Oficial de Auditoría y Cumplimiento UE en formato Markdown (`.md`)** firmado con el hash `SHA-256` de la cadena SIEM. |
| `/auth/compliance/report.pdf` | `GET` | Genera y descarga el **Informe Oficial de Auditoría y Cumplimiento UE en formato PDF nativo (`application/pdf` — PDF 1.4 multipágina)**. |
| `/auth/compliance/audit-log` | `GET` | Devuelve la cadena de eventos SIEM (`CEF:0`), la verificación matemática de integridad `SHA-256` (`chain_integrity.valid`) y los expedientes de incidentes NIS2. |
| `/auth/compliance/incident` | `POST` | Registra un incidente significativo NIS2 Art. 23 / DORA Art. 19 y calcula automáticamente los vencimientos de **24h (Alerta Temprana)** y **72h (Reporte CSIRT)**. |
| `/auth/compliance/sbom` | `GET` | Exporta el **Software Bill of Materials (SBOM)** en formato oficial **CycloneDX 1.5 JSON** requerido por la Cyber Resilience Act (CRA). |

---

## 5. Cómo Activar o Desactivar las Políticas de Seguridad

### 5.1 Desde el Panel de Control Web (`Security & EU Compliance`)
1. Accede a **`https://sarrera.local/#/certificates`** (menú lateral **Security & EU Compliance**).
2. En la **Pestaña 1 (`1. Políticas (ON/OFF), Marcos UE & Capas`)**, encontrarás el **Control Interactivo de Políticas de Seguridad** con interruptores (`Switch`) en tiempo real para las 8 políticas:
   - **`enforce_ztna_rbac`**: Verificación Zero-Trust `forward_auth` y lista `allowed_portals` por usuario/grupo.
   - **`enforce_bruteforce_lockout`**: Bloqueo automático HTTP `429` tras intentos fallidos de login.
   - **`enforce_mfa_admin_policy`**: Exigencia y auditoría MFA TOTP (`RFC 6238`) para cuentas privilegiadas.
   - **`enforce_siem_hash_chain`**: Firma criptográfica `SHA-256` encadenada y exportación SIEM `CEF:0`.
   - **`enforce_gdpr_pseudonymization`**: Soberanía local 100% On-Premise y seudonimización RGPD Art. 32.
   - **`enforce_dora_qos_resilience`**: Control continuo de capacidad GPU/NPU, colas prioritarias y *failover* DORA.
   - **`enforce_cra_sbom_exposure`**: Exposición y verificación continua de inventario `SBOM CycloneDX 1.5` (CRA).
   - **`enforce_drp_immutable_backup`**: Exigencia de manifiesto `SHA256SUMS` y cifrado `AES-256-CBC` en copias 3-2-1.
3. También dispones del botón rápido **Activar Todas (Modo Estricto UE)** y de interruptores directos en cada una de las 6 filas de la tabla de Capas Técnicas. Cada cambio persiste en `/data/auth_state.json`, recalcula la puntuación de cumplimiento y registra un evento firmado `SECURITY_POLICY_TOGGLED` en la cadena SIEM.

### 5.2 Por API REST / CLI (`curl`)
```bash
# Desactivar o activar una política concreta:
curl -sk -b cookies.txt -X POST https://sarrera.local/auth/compliance/policies \
  -H "Content-Type: application/json" \
  -d '{"policy_id": "enforce_bruteforce_lockout", "enabled": true}'
```

---

## 6. Cómo Generar y Descargar los Informes en Markdown (`.MD`) y PDF (`.PDF`)

### 6.1 Desde el Panel de Control Web
En la esquina superior derecha de **`Security & EU Compliance` (`/#/certificates`)** (y también dentro del panel de políticas) tienes dos botones directos:
- **Botón `Informe Markdown (.MD)`**: Descarga automáticamente el fichero `sarrera-eu-compliance-report.md` en tu equipo y abre además un visor interactivo con botón de copia en 1 clic.
- **Botón `Descargar PDF (.PDF)`**: Descarga directamente el documento binario multipágina `sarrera-eu-compliance-report-YYYYMMDD.pdf` generado por el motor nativo PDF-1.4 de Sarrera.

### 6.2 Por Línea de Comandos (`curl`)
```bash
# 1. Descargar el Informe Oficial en Markdown (.md):
curl -sk -b cookies.txt https://sarrera.local/auth/compliance/report.md \
  -o sarrera-eu-compliance-report.md

# 2. Descargar el Informe Oficial en PDF (.pdf):
curl -sk -b cookies.txt https://sarrera.local/auth/compliance/report.pdf \
  -o sarrera-eu-compliance-report.pdf
```

