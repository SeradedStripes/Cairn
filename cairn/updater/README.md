# Updater

Three independent workers: app updater, self updater, image updater.

## App updater

- Polls pending deployments every `updater_poll_seconds`.
- Claims a row only while it is still `pending` (`pending` -> `running` -> `succeeded`/`failed`).
- Reads stored Compose, writes env to `<data_dir>/apps/<app-uid>/.env`.
- Stores Compose at `<data_dir>/apps/<app-uid>/compose.yaml` so relative paths resolve.
- Generates the deployment image override, runs `nerdctl compose up`.
- Actions: `deploy`, `stop`, `restart`, `update`.
- `update` pulls the latest image first, then redeploys with forced recreate.
- `stop` unpublishes routes and removes containers.
- `restart` redeploys rolling services as fresh candidates.
- Transform always connects services to `cairn-app-<app-uid>`; candidates also join `proxy_network`.
- Failures store the error message on the deployment row.

## Traefik sync

- Separate loop reconciles entrypoints/ports with stored routing.
- Runs every few seconds and on every Settings save.
- Rewrites `traefik.yml`, recreates Traefik only when the generated set changes.

## Self updater

- Runs only with the `self_update` flag and `self_update_manifest_url` set.
- Manifest and binary URLs must be HTTPS.
- Manifest JSON fields: `version`, `url`, `sha256`.
- Downloads, verifies SHA-256, stages beside the executable, atomically replaces it, restores the old one on failure.

## Container updater

- Server page compares running Cairn/Traefik images against GHCR `latest`.
- Check is metadata-only - no layers pulled.
- Full pull only when an update runs.
- `CAIRN_UPDATE_PULL_POLICY=never` or local refs compare local image IDs instead.
- Update runs in a detached helper container (host nerdctl + containerd socket).
- Recreates Cairn first, then Traefik only if its digest changed (blue/green).
- Rolls back Cairn or Traefik independently if the new one does not come up.
- App containers are never touched.
- Traefik image: `ghcr.io/seradedstripes/cairn-traefik:latest`, override with `CAIRN_TRAEFIK_IMAGE`.
- Needs the installer-saved files under `/etc/cairn` - run the matching installer once on old installs.
