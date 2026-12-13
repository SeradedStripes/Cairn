# Proxy

The proxy module transforms Compose services and publishes their active backend through Traefik's file provider.
The `proxy` feature flag enables the rolling cutover path.
Every deploy still goes through this transformer so each app gets its shared network.

## Networks

Cairn creates a stable external network named `cairn-app-<app-uid>` for each app.
All services in the app join that network, so services in different apps can use the same container ports.
Rolling candidates also join the configured Traefik network.
A service that publishes host ports in Compose can still conflict with other apps on those host ports.

## Rolling routing

Rolling routing is configured per service in the app Settings.
Compose Traefik labels are not used for routing anymore.
Set the fields below before the next rolling deploy of an existing service.

The HTTP fields are a host and a container port.
Cairn publishes a router matching `Host(<host>)` on the `web` entrypoint.
It forwards to the candidate backend at the configured container port.
With HTTPS enabled for the service, Cairn also publishes a `websecure` router with the `letsencrypt` certificate resolver.
HTTPS deploys require a LetsEncrypt email configured on the Server page.

The TCP and UDP fields are separate lists with one `entrypoint:port` per line.
The port is the container port on the candidate.
TCP routes use a catch-all `HostSNI(*)` rule on the named entrypoint.
UDP routes have no rule and forward on the named entrypoint.
Entrypoints are static Traefik config.
Cairn maintains the `entryPoints` section of `traefik.yml` from the configured routes.
Existing entrypoints keep their configured addresses.
A missing entrypoint is created listening on the route target port.
Cairn publishes the needed host ports through a generated Compose override.
Traefik is recreated only when the entrypoint or published-port set changes.
The updater reconciles this continuously, so route changes in Settings apply automatically and failed applies retry.
Recreates are blue/green: the next container starts in the current container's network namespace and binds the same entrypoints with `reusePort`.
The old container drains gracefully and is removed, then the next container takes its name.
Every entrypoint uses `reusePort` with a 10s request-accept grace period and a 30s shutdown grace period.
The Traefik service also has a 45s stop grace period so shutdowns are not cut short.
Normal rolling deploys publish dynamicconfig and never restart Traefik.
Entrypoint changes briefly interrupt routed traffic while Traefik restarts.
Rewriting `traefik.yml` preserves its settings semantically but not comments or formatting.
For DNS on port 53, routes such as `dns-tcp:53` and `dns-udp:53` create entrypoints on `:53` and `:53/udp`.

Rolling services cannot publish host ports because the old and candidate containers run at the same time.
Rolling services cannot use `network_mode`.

## Cutover

Cairn edits the Compose document before passing it to nerdctl.
When an app has env content, every service gets the app `.env` file as an `env_file` unless it already references a `.env` file.
The candidate uses a unique container name and joins the per-app network plus the configured Traefik network.
Cairn reads the candidate's IPv4 address on the Traefik network from `nerdctl inspect` and publishes that address as the backend.
Cairn waits up to 120 seconds for the candidate to report healthy when nerdctl exposes a health status.
Without a reported health status, Cairn waits until the candidate is running.
Cairn atomically replaces one YAML dynamic config file per service.
After a two-second propagation grace period, it removes previous containers with Cairn's service label.
The grace period does not confirm that Traefik has reloaded the file.
Stopping a rolling service removes its dynamic config file and its labeled containers.

Traefik must use the file provider with watch enabled.
Mount `proxy_dynamic_dir` into Traefik's dynamic config directory.
Attach Traefik to the external network named by `proxy_network`.
Named Compose volumes without an explicit name receive stable per-app names across candidate projects.
