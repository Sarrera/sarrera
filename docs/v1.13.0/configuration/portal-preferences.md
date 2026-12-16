# Portal Preferences (Themes & Languages)

> [!NOTE] **Available since v1.11.0.**

The Sarrera Web Portal includes a persistent **Settings** menu accessible from the gear icon (`⚙️`) in:

- The **Admin Portal** top bar and left sidebar (`Configuración` / `Settings` / `Ezarpenak` / `Configuració`, `/settings`).
- The **Landing Page**, **Sign-In Screen**, and **Developer Workspace** top bars via a quick Settings dialog.

All preferences are saved per browser in `localStorage` (`sarrera_ui_theme` and `sarrera_ui_lang`) and take effect immediately without reloading.

---

## 1. Visual Theme Modes (5 Themes)

| Theme Mode | ID | Description |
| :--- | :--- | :--- |
| **Dark (Sarrera)** *(Default)* | `dark` | Default datacenter palette (`#0B0F19`) with electric indigo and neon cyan accents. |
| **Light (Enterprise)** | `light` | Daylight-friendly crisp white/slate surfaces (`#F1F5F9` / `#FFFFFF`) for bright office environments. |
| **System (Auto)** | `system` | Automatically follows your OS light or dark preference (`Brightness`). |
| **Midnight Ocean** | `midnight` | Deep navy canvas (`#08111E`) with sky-blue and teal highlights for extended NOC sessions. |
| **High Contrast (AAA)** | `high_contrast` | Pure black canvas (`#000000`), high-definition borders, and maximum contrast (WCAG AAA). |

---

## 2. Supported Languages (4 Languages)

* **Español (`es`)** *(Default)* — Castellano
* **English (`en`)** — English (US/UK)
* **Euskara (`eu`)** — Euskara
* **Català (`ca`)** — Català
