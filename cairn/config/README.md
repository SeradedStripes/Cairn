# Config

- Default file: `/etc/cairn/config.json` (missing default is fine).
- `CAIRN_CONFIG` points at a different file (missing named file is an error).
- Environment variables override file values.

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

## Flags

- Boolean map in the config file, read with `Config.enabled(name)`.
- Unset means disabled.
- `auth` - require login.
- `proxy` - Traefik rolling cutovers for rolling services.
- `self_update` - enable the self updater (also needs an HTTPS manifest URL).

## Polling

- `updater_poll_seconds` - app deployment polling.
- `self_update_poll_seconds` - self-update check interval.
- Mount `proxy_dynamic_dir` into Traefik and attach it to `proxy_network`.
