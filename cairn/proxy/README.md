# Proxy

- Transforms Compose and publishes the active backend via Traefik's file provider.
- The `proxy` flag enables rolling cutovers.
- Every deploy runs the transformer, so each app gets its shared network.

## Networks

- Per-app external network: `cairn-app-<app-uid>`.
- All app services join it, so apps can reuse container ports.
- Rolling candidates also join `proxy_network`.
- Host-published ports can still conflict across apps.

## Routing

- Set per service in app Settings - Compose Traefik labels are ignored.
- HTTP: `Host(<host>)` on `web` -> candidate container port.
- HTTPS: adds `websecure` + `letsencrypt` resolver (needs the Server-page email).
- TCP: `entrypoint:port` lines, `HostSNI(*)` on the named entrypoint.
- UDP: `entrypoint:port` lines, no rule.
- Entrypoints are static config - Cairn maintains `entryPoints` in `traefik.yml`.
- Missing entrypoints are created on the route target port; host ports go in a generated override.
- Traefik recreates only when that set changes, blue/green with `reusePort`.
- Normal rolling deploys never restart Traefik.
- Rewriting `traefik.yml` keeps settings, not comments/formatting.

## Limits

- Rolling services cannot publish host ports (old + candidate run together).
- Rolling services cannot use `network_mode`.

## Cutover

- Candidate gets a unique name, joins per-app + Traefik networks, gets the app `.env` as `env_file` unless it already references one.
- Wait up to 120s for healthy (or running), publish backend IP from `nerdctl inspect`.
- Atomically replace one dynamic config file per service.
- Grace period 2s (propagation only, no Traefik acknowledgement), then retire old containers.
- Stop removes the service's config file and containers.

## Traefik setup

- File provider with `watch: true` on the mounted `proxy_dynamic_dir`.
- Attached to the external `proxy_network`.
- Named volumes get stable per-app names.
