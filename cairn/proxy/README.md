# Proxy

The proxy module transforms rolling HTTP Compose services and publishes their active backend through Traefik's file provider.
The `proxy` feature flag enables the rolling cutover path.

## Compose requirements

A rolling service needs a standard Traefik router rule label.
Its backend port comes from the matching Traefik service port label or the first Compose `expose` port.
Rolling services cannot publish host ports because the old and candidate containers run at the same time.
Rolling services cannot use `network_mode` and currently support one HTTP router rule each.

```yaml
services:
  web:
    image: nginx
    expose:
      - "8080"
    labels:
      traefik.http.routers.web.rule: "Host(`example.com`)"
      traefik.http.routers.web.entrypoints: websecure
      traefik.http.routers.web.tls: "true"
```

`traefik.http.routers.web.service` can select a named Traefik service.
When present, the backend port is read from `traefik.http.services.<name>.loadbalancer.server.port`.
Without that port label, Cairn uses the first Compose `expose` port.

## Cutover

Cairn edits the Compose document before passing it to nerdctl.
The candidate uses a unique container name and joins the per-app network plus the configured Traefik network.
Cairn reads the candidate's IPv4 address on the Traefik network from `nerdctl inspect` and publishes that address as the backend.
Cairn waits up to 120 seconds for the candidate to report healthy when nerdctl exposes a health status.
Without a reported health status, Cairn waits until the candidate is running.
Cairn atomically replaces one YAML dynamic config file per service.
After a two-second propagation grace period, it removes previous containers with Cairn's service label.
The grace period does not confirm that Traefik has reloaded the file.

Traefik must use the file provider with watch enabled.
Mount `proxy_dynamic_dir` into Traefik's dynamic config directory.
Attach Traefik to the external network named by `proxy_network`.
Cairn creates a stable external network for each app.
Compose services are attached to that app network so candidates can reach existing app services.
Named Compose volumes without an explicit name receive stable per-app names across candidate projects.

TCP and UDP routing remain manual and do not use this HTTP cutover path.
