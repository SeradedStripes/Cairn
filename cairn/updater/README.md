# Updater

The updater has two independent workers.
The app updater deploys queued application images.
The self updater updates the Cairn executable.

## App updater

The app updater polls for pending DB deployments every `updater_poll_seconds`.
It claims each row by changing its status from `pending` to `running` only when it is still pending.
It reads the app's stored Compose source and generates an override for the selected service's deployment image.
It writes the app env content to `<data_dir>/apps/<app-uid>/.env` for deploys and restarts.
It passes the Compose source and image override to `nerdctl compose up`, preserving the app's Compose settings.
The transformed Compose file is stored under `<data_dir>/apps/<app-uid>/compose.yaml` so relative paths resolve from a stable per-app directory.
It records `succeeded` or `failed` and stores an error message on failure.
With the `proxy` flag enabled, rolling services are transformed before nerdctl receives the Compose file.
Every deployment is transformed so all services in an app share the stable network named `cairn-app-<app-uid>`.
Rolling routing comes from the service fields configured in app Settings, not from Compose labels.
Rolling services cannot publish host ports because candidates run alongside the current container.
The transformer connects app services to the per-app network and the candidate to `proxy_network`.
Traefik must be attached to `proxy_network` and watch `proxy_dynamic_dir` through its file provider.
Cairn waits for a reported healthy status and otherwise waits for the candidate to be running before publishing the route.
An unhealthy candidate fails the deployment and is removed.
Cairn atomically replaces the Traefik dynamic config, allows a two-second propagation grace period, and then retires the previous labeled containers.
The two-second delay is a propagation grace period, not an acknowledgement from Traefik.
Deployment actions are `deploy`, `stop`, `restart`, and `update`.
Update actions pull the latest image first, then redeploy the service with a forced recreate.
A separate sync loop reconciles Traefik entrypoints with the stored service routing every few seconds and on every Settings save.
It rewrites `traefik.yml` and recreates Traefik only when the entrypoint or published-port set changes.
Stop actions unpublish rolling routes and remove the service containers.
Restart actions redeploy rolling services as fresh candidates.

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

The Server page checks the public GHCR `latest` images against the images currently running as Cairn and Traefik.
The check reads the registry image index, platform manifest, and image config without pulling image layers.
The full images are pulled only when an update runs.
When `CAIRN_UPDATE_PULL_POLICY` is `never` or an image reference is local, the check compares locally stored image IDs instead.
The update operation runs in a detached helper container so the updater remains alive while Cairn is recreated.
The helper uses the host nerdctl binary mounted at its original path and the host containerd socket.
It recreates the Cairn Compose service and then the Traefik service only when the Traefik image digest changed.
Traefik replacement is blue/green: the next container starts in the current network namespace, the old one drains, and the next takes its name.
Application containers are not touched.
The helper waits for the new Cairn web endpoint to respond and restores the previous Cairn image if it does not become ready.
If the Traefik recreate fails, it restores the previous Traefik image.
The Traefik image reference defaults to `ghcr.io/seradedstripes/cairn-traefik:latest` and can be set with `CAIRN_TRAEFIK_IMAGE`.
The installer saves the Compose file and its environment under `/etc/cairn` so updates do not depend on the source checkout.
Existing installations must run the matching installer once to save these files before using container updates.
