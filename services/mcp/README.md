# sarrera-mcp-server

An [MCP](https://modelcontextprotocol.io) server (zero external Python dependencies) exposing Sarrera Control Plane telemetry, quota fairness, VRAM sizing, 3-layer governance policies, compliance posture, and async CSV reporting to AI assistants.

> **Security default:** Read-only (`--allow-write-tools=false`). Write tools (`create_consumption_report`, `publish_system_banner`, `simulate_qos_burst`) are hidden and rejected unless explicitly opted in.

## Configuration

| Flag | Env var | Default | Description |
|---|---|---|---|
| `--sarrera-url` | `SARRERA_BASE_URL` | `http://caddy:80` | Sarrera apex URL |
| _(env-only)_ | `SARRERA_API_TOKEN` | — | Service Account token (`sarrera_sa_...`) for `stdio` |
| `--transport` | `SARRERA_MCP_TRANSPORT` | `stdio` | `stdio` or `http` |
| `--allow-write-tools` | `SARRERA_ALLOW_WRITE_TOOLS` | `false` | Expose mutating tools |
| `--listen-port` | `SARRERA_MCP_LISTEN_PORT` | `8004` | Port for HTTP transport |

## Claude Code / Cursor / Antigravity Config (`stdio`)

```json
{
  "mcpServers": {
    "sarrera": {
      "command": "python3",
      "args": ["/path/to/sarrera/services/mcp/server.py", "--transport", "stdio"],
      "env": {
        "SARRERA_BASE_URL": "https://sarrera.local",
        "SARRERA_API_TOKEN": "<your-service-account-token>"
      }
    }
  }
}
```
