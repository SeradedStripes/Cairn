# Updater

The updater has two independent workers.
The app updater deploys queued application images.
The self updater updates the Cairn executable.

## App updater

The app updater polls for pending DB deployments every `updater_poll_seconds`.
It claims each row by changing its status from `pending` to `running` only when it is still pending.
It reads the app's stored Compose source and generates an override for the selected service's deployment image.
It passes the Compose source and image override to `nerdctl compose up`, preserving the app's Compose settings.
The transformed Compose file is stored under `<data_dir>/apps/<app-uid>/compose.yaml` so relative paths resolve from a stable per-app directory.
It records `succeeded` or `failed` and stores an error message on failure.
With the `proxy` flag enabled, rolling services are transformed before nerdctl receives the Compose file.
Rolling services require `traefik.http.routers.<name>.rule` and either a Traefik backend port label or an `expose` port.
Rolling services cannot publish host ports because candidates run alongside the current container.
The transformer connects app services to a stable per-app network and the candidate to `proxy_network`.
Traefik must be attached to `proxy_network` and watch `proxy_dynamic_dir` through its file provider.
Cairn waits for a reported healthy status and otherwise waits for the candidate to be running before publishing the route.
An unhealthy candidate fails the deployment and is removed.
Cairn atomically replaces the Traefik dynamic config, allows a two-second propagation grace period, and then retires the previous labeled containers.
The two-second delay is a propagation grace period, not an acknowledgement from Traefik.
TCP and UDP services remain manually configured and should not use the HTTP rolling route path.

## Self updater

The self updater starts only when the `self_update` feature flag is enabled and `self_update_manifest_url` is set.
Both manifest and binary URLs must use HTTPS.
The manifest is JSON with `version`, `url`, and `sha256` fields.

```json
{
  "version": "0.0.2",
  "url": "https://releases.example.test/cairn-linux-amd64",
  "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
}
```

The updater downloads the binary, verifies its SHA-256 checksum, stages it beside the current executable, and replaces the executable atomically.
It then replaces the running process with the updated executable.
If the process replacement fails, it restores the prior executable.
The release tag script updates both `cairn/v.mod` and `updater.cairn_version` in the same commit.

## Container updater

The Server page checks the public GHCR `latest` image against the image currently running as Cairn.
The check reads the registry image index, platform manifest, and image config without pulling image layers.
The full image is pulled only when an update runs.
When `CAIRN_UPDATE_PULL_POLICY` is `never` or the image reference is local, the check compares locally stored image IDs instead.
The update operation runs in a detached helper container so the updater remains alive while Cairn is recreated.
The helper uses the host nerdctl binary mounted at its original path and the host containerd socket.
It recreates only the Cairn Compose service and does not touch Traefik or application containers.
The helper waits for the new Cairn web endpoint to respond and restores the previous image if it does not become ready.
The installer saves the Compose file and its environment under `/etc/cairn` so updates do not depend on the source checkout.
Existing installations must run the matching installer once to save these files before using container updates.
