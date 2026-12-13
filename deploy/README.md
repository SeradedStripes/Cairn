# First install and OCI images

GitHub Actions runs formatting checks, tests, and a Cairn build on pull requests and pushes to `main`.
On `v*` tags, CI publishes `ghcr.io/seradedstripes/cairn` with the version tag and `latest`.
CI publishes `ghcr.io/seradedstripes/cairn-traefik` only when `docker/traefik` changed since the previous version tag.
The Traefik image is otherwise left untouched, so its `latest` digest only moves when its content changes.
The initial OCI images target `linux/amd64` and use Alpine-based runtime images.
Cairn is statically linked in CI so the binary runs on Alpine without a glibc compatibility layer.
CI also builds Cairn with `-prod`, which is what makes `$embed_file` put the HTML, migrations, and shell scripts inside the binary instead of reading them from the build tree at runtime.
Both GHCR packages must be public so the installer can pull them without registry credentials.

## Host requirements

The host must have containerd, nerdctl with Compose support, and the CNI plugin binaries.
Use the static nerdctl release binary because the Alpine-based Cairn image runs the host nerdctl binary directly.
The installer does not install or configure containerd.
It mounts the containerd socket, nerdctl binary, nerdctl data root, containerd root, and CNI directories into Cairn so its app updater can deploy sibling containers.
The nerdctl binary is mounted at its host path because containerd records that path for the container log driver.
Cairn mounts the containerd root read-only so nerdctl can read image snapshot layers while creating containers.
Cairn runs with host networking, the host PID namespace, and privileged mode because nerdctl executes CNI plugins against the host network namespace.
The installer creates the CNI config directory when missing.
Cairn needs write access to the CNI config directory because it creates stable per-app networks.

## Install

Check out the Cairn repository on the host and run:

```sh
sudo ./scripts/install.sh
```

The installer creates `/etc/cairn/config.json`, a persistent `/var/lib/cairn` directory, and the `cairn-traefik` network when they are missing.
It starts Cairn and Traefik with `nerdctl compose`.
On reinstall, it recreates services whose image or Compose configuration changed.
It saves the Compose file and resolved install settings under `/etc/cairn` for future Cairn-only image updates.
Cairn's image starts its bundled single-node rqlite process before starting the Cairn server.
The rqlite database is persisted under `/var/lib/cairn/rqlite`.
The first-run administrator account is created through the web setup page on `CAIRN_WEB_PORT`, which defaults to `8080`.

Set `CAIRN_VERSION` before running the installer to select a published version instead of `latest`.
Set `CAIRN_HOST_CONTAINERD_SOCKET`, `CAIRN_HOST_DATA_DIR`, `CAIRN_HOST_CONFIG`, `NERDCTL_DATA_DIR`, `CONTAINERD_ROOT_DIR`, `CNI_BIN_DIR`, `CNI_CONF_DIR`, `CNI_DATA_DIR`, or `CAIRN_WEB_PORT` to override host paths and ports.
Set `TRAEFIK_HTTP_PORT` and `TRAEFIK_HTTPS_PORT` to change Traefik's host ports.
Set `CAIRN_PULL_POLICY=never` only when both images have already been loaded into the host containerd image store.
The installer detects CNI plugins in `/opt/cni/bin` or Alpine's `/usr/libexec/cni`.
The default CNI config path is `/etc/cni/net.d`.
Existing Cairn and Traefik config files are preserved by the installer.

## Traefik configuration

The Traefik OCI image includes a file provider watching `/var/lib/cairn/traefik/dynamic`.
The installer bind-mounts Cairn's dynamic config directory into Traefik read-only.
Set a LetsEncrypt email on the Server page to enable ACME certificate issuance.
Cairn then maintains a `letsencrypt` certificate resolver in the static config using the HTTP challenge.
Certificates are stored under the Traefik state directory in the data directory.
A custom certificate resolver in `traefik.yml` is replaced once an email is set.
Clearing the email removes the resolver again.

The installer exposes ports `80` and `443` for Traefik.
Traefik runs on the host network so its entrypoints bind host ports directly, which blue/green replacement relies on.
`TRAEFIK_HTTP_PORT` and `TRAEFIK_HTTPS_PORT` are templated into the static config on first install.
Existing installs keep their configured entrypoint addresses when switching to host networking.
Installs that predate host networking migrate automatically on their next Traefik recreate through the generated Compose override.
No installer rerun is needed for that switch.
TCP and UDP rolling routes use named entrypoints from the static Traefik config.
Cairn is bind-mounted the host `traefik.yml` read-write and maintains its `entryPoints` section.
Existing custom entrypoints keep their addresses.
Missing entrypoints are created on the route target port and published through a generated Compose override.
Every entrypoint uses `reusePort` with graceful shutdown timeouts.
Rewriting `traefik.yml` preserves settings semantically but not comments or formatting.
Traefik is recreated only when that generated set changes, which briefly interrupts routed traffic.
For example, DNS routing can use a `dns-tcp` entrypoint on `:53` and a `dns-udp` entrypoint on `:53/udp`.
Cairn uses host networking and listens directly on `CAIRN_WEB_PORT`, which defaults to `8080`.
Keep the web UI on a trusted network until first-run setup and authentication configuration are complete.
