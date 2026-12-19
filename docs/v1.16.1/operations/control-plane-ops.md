# Control Plane Operations: Efficiency, Notifications, Banners & CSV Reports

> [!NOTE] **Available since v1.16.0.**

Sarrera v1.16.0 introduces a suite of Run:ai-inspired operational capabilities inside the Control Plane — separating allocated capacity from real utilization, adding multi-channel alerting, global system banners, asynchronous CSV exports, and an interactive 7-step Guided Tour.

## 1. Real Efficiency, Idle VRAM & Cluster Health Verdicts

The **Overview** dashboard (`/admin`) and **Capacity & Queues** view (`/capacity`) now surface:

- **Global Filter Bar**: Filter dashboards by time window (`1h` / `24h` / `7d` / `30d`), Node Pool, and Tier.
- **Per-Pool Cluster Health Verdict**: Classifies each Node Pool as `HEALTHY`, `DEGRADED`, or `STUCK`, explicitly distinguishing a full pool (`pool_saturated`) from a stuck scheduler (`scheduler_stuck`) or unreachable machines (`nodes_offline`).
- **Idle Allocated VRAM**: Tracks loaded Ollama/Magnitude models holding GPU memory without active traffic beyond `idle_threshold_sec` (default `600s`).
- **Queue Wait-Time Percentiles**: Computes `avg`, `P50`, `P95`, `P99`, and histogram buckets (`<1s`, `1-5s`, `5-15s`, `15-60s`, `>60s`).
- **Tier Efficiency Ranking**: Categorizes tiers as `WELL_UTILIZED` (≥60%), `UNDER_UTILIZED` (15–60%), or `IDLE` (<15%).

```bash
curl -sk -H "Authorization: Bearer $SARRERA_SA_TOKEN" \
  "https://sarrera.local/admin/discovery/analytics/cluster-health"

curl -sk -H "Authorization: Bearer $SARRERA_SA_TOKEN" \
  "https://sarrera.local/admin/discovery/analytics/efficiency?idle_threshold_sec=600"
```

## 2. Multi-Channel Notifications & System Banners

Configured under **Settings → Notifications & Banners** (`/settings?tab=notifications`):

- **SMTP Server** with non-destructive **Verify Connection** (`EHLO`, optional `STARTTLS`/login, `NOOP`, optional recipient check — never sends real mail). Passwords are never returned by `GET /auth/notifications/config`.
- **Slack & Generic JSON Webhooks** with SSRF protection (only `http`/`https`, cloud metadata IPs like `169.254.169.254` blocked) and one-click **Test**.
- **System Notification Banners**: Admin-published announcements (`info`, `warning`, `critical`) visible across both the Admin Console and Developer Workspace, with optional expiration and *"No mostrar"* persistence in `localStorage`.

```bash
curl -sk -X POST https://sarrera.local/auth/notifications/banners \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"title":"Maintenance","message":"GPU-02 reboot at 22:00 UTC","severity":"warning","dismissible":true,"expires_in_hours":12}'
```

## 3. Asynchronous CSV Reports (`Users → CSV Reports`)

Generate downloadable UTF-8 CSV exports across 4 report types with lifecycle `pending → processing → ready | failed`:

- `token_consumption` (segmented by `group` or `user`)
- `efficiency_utilization` (idle VRAM models + tier ranking)
- `quota_fairness` (Deserved vs Allocated vs Limit matrix)
- `compliance_siem` (SHA-256 hash-chained SIEM events)

```bash
# Trigger report
curl -sk -X POST https://sarrera.local/auth/reports \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"name":"Q4 Fairness Audit","report_type":"quota_fairness","segment_by":"group"}'

# Download CSV once ready
curl -sk -H "Authorization: Bearer $ADMIN_TOKEN" \
  "https://sarrera.local/auth/reports/<REPORT_ID>/download" -o fairness.csv
```

## 4. Guided Tour
Click the compass icon in the top bar (or **Settings → Tour Guiado**) to launch the 7-step interactive onboarding walkthrough covering all Sarrera Control Plane modules.
