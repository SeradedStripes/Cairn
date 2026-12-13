# Config

Cairn reads `/etc/cairn/config.json` by default.
Set `CAIRN_CONFIG` to load a different file.
A missing default file is fine, but a missing file named by `CAIRN_CONFIG` is an error.

Environment variables override values from the file.

| Variable | Field |
| --- | --- |
| `CAIRN_CONTAINERD_SOCKET` | `containerd_socket` |
| `CAIRN_NERDCTL` | `nerdctl_bin` |
| `CAIRN_DATA_DIR` | `data_dir` |
| `CAIRN_RQLITE_ADDR` | `rqlite_addr` |
| `CAIRN_WEB_ADDR` | `web_addr` |
| `CAIRN_AUTH_SESSION_TTL_HOURS` | `auth_session_ttl_hours` |
| `CAIRN_UPDATER_POLL_SECONDS` | `updater_poll_seconds` |
| `CAIRN_SELF_UPDATE_POLL_SECONDS` | `self_update_poll_seconds` |
| `CAIRN_SELF_UPDATE_MANIFEST_URL` | `self_update_manifest_url` |
| `CAIRN_PROXY_DYNAMIC_DIR` | `proxy_dynamic_dir` |
| `CAIRN_PROXY_NETWORK` | `proxy_network` |
| `CAIRN_TRAEFIK_CONFIG` | `traefik_config` |
| `CAIRN_COMPOSE_FILE` | `traefik_compose_file` |
| `CAIRN_COMPOSE_ENV` | `traefik_compose_env` |
| `CAIRN_TRAEFIK_PORTS_OVERRIDE` | `traefik_ports_override` |

Example:

```json
{
  "containerd_socket": "/run/containerd/containerd.sock",
  "nerdctl_bin": "nerdctl",
  "data_dir": "/var/lib/cairn",
  "rqlite_addr": "http://127.0.0.1:4001",
  "web_addr": ":8080",
  "auth_session_ttl_hours": 168,
  "updater_poll_seconds": 5,
  "self_update_poll_seconds": 21600,
  "self_update_manifest_url": "",
  "proxy_dynamic_dir": "/var/lib/cairn/traefik/dynamic",
  "proxy_network": "cairn-traefik",
  "traefik_config": "/etc/cairn/traefik.yml",
  "traefik_compose_file": "/etc/cairn/compose.yaml",
  "traefik_compose_env": "/etc/cairn/compose.env",
  "traefik_ports_override": "/var/lib/cairn/traefik-ports.yaml",
  "flags": {
    "auth": true,
    "proxy": true,
    "self_update": false
  }
}
```

Feature flags are a boolean map.
Read them with `Config.enabled(name)`.
An unset flag is disabled.

The app updater runs continuously and checks the DB for pending deployments.
The self updater requires the `self_update` flag and an HTTPS manifest URL.
`updater_poll_seconds` controls app deployment polling.
`self_update_poll_seconds` controls the self-update check interval.
The proxy flag enables Compose-aware Traefik cutovers for rolling services.
Mount `proxy_dynamic_dir` into Traefik's file provider and attach Traefik to `proxy_network`.
