# First install and OCI images

## Images

- CI publishes `ghcr.io/seradedstripes/cairn` on `v*` tags (version tag + `latest`).
- `cairn-traefik` republishes only when `docker/traefik/` changed - see [../docker/traefik/README.md](../docker/traefik/README.md).
- Images target `linux/amd64`, Alpine-based.
- Cairn is built static + `-prod`, so embedded files ship inside the binary.
- Both GHCR packages must stay public (installer pulls without credentials).

## Host requirements

- Linux amd64, containerd, nerdctl with Compose, CNI plugins.
- The installer installs none of containerd/nerdctl/CNI.
- Use the static nerdctl binary - the Cairn image runs the host binary directly, mounted at its host path.
- Cairn runs privileged with host networking + host PID namespace.
- It gets the containerd socket, nerdctl data root, containerd root (read-only), and CNI dirs mounted in.
- CNI config dir must be writable (Cairn creates per-app networks).
- CNI plugins detected in `/opt/cni/bin` or `/usr/libexec/cni`; config defaults to `/etc/cni/net.d`.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/SeradedStripes/Cairn/main/scripts/install.sh | sudo sh
```

- Creates `/etc/cairn/config.json`, `/var/lib/cairn`, and the `cairn-traefik` network if missing.
- Starts Cairn + Traefik with `nerdctl compose`.
- Reinstall recreates only services whose image/config changed.
- Saves Compose + resolved settings under `/etc/cairn` for later image updates.
- Preserves existing Cairn/Traefik config files.
- Bundled single-node rqlite starts before the server; data in `/var/lib/cairn/rqlite`.
- First administrator is created on the setup page at `CAIRN_WEB_PORT` (default `8080`).

## Installer options

- `CAIRN_VERSION` - published Cairn version instead of `latest`.
- `TRAEFIK_IMAGE` - Traefik image reference.
- `TRAEFIK_HTTP_PORT`, `TRAEFIK_HTTPS_PORT` - Traefik host ports.
- `CAIRN_PULL_POLICY=never` - only when both images are already in the host store.
- Path overrides: `CAIRN_HOST_CONTAINERD_SOCKET`, `CAIRN_HOST_DATA_DIR`, `CAIRN_HOST_CONFIG`, `NERDCTL_DATA_DIR`, `CONTAINERD_ROOT_DIR`, `CNI_BIN_DIR`, `CNI_CONF_DIR`, `CAIRN_WEB_PORT`.

## Traefik configuration

- The image watches `/var/lib/cairn/traefik/dynamic` (mounted read-only into Traefik).
- Set the LetsEncrypt email on the Server page to enable ACME (HTTP challenge, certs in the data dir).
- Setting the email replaces any custom resolver in `traefik.yml`; clearing it removes Cairn's resolver.
- Traefik uses host networking, so entrypoints bind host ports directly (blue/green relies on this).
- `TRAEFIK_HTTP_PORT`/`TRAEFIK_HTTPS_PORT` template into the static config on first install.
- Pre-host-networking installs migrate on their next Traefik recreate - no installer rerun needed.
- Cairn mounts host `traefik.yml` read-write and maintains its `entryPoints`.
- Existing entrypoint addresses are kept; missing ones are created on the route target port.
- Needed host ports are published via a generated Compose override.
- Every entrypoint uses `reusePort` with graceful shutdown timeouts.
- Traefik recreates only when the generated set changes, briefly interrupting routed traffic.
- Rewriting `traefik.yml` keeps settings, not comments/formatting.
- Keep the web UI on a trusted network until setup and auth are complete.
