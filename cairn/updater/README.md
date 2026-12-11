# Updater

The updater has two independent workers.
The app updater deploys queued application images.
The self updater updates the Cairn executable.

## App updater

The app updater polls for pending DB deployments every `updater_poll_seconds`.
It claims each row by changing its status from `pending` to `running` only when it is still pending.
It reads the app's stored Compose source and generates an override for the selected service's deployment image.
It passes the Compose source and override to `nerdctl compose up`, which applies the app's existing ports, environment, volumes, networks, and other Compose settings.
The transformed Compose file is stored under `<data_dir>/apps/<app-uid>/compose.yaml` so relative paths resolve from a stable per-app directory.
It records `succeeded` or `failed` and stores an error message on failure.
The updater runs the Compose transformer before writing the source passed to nerdctl.
The current transformer is an identity transform, so Traefik support can add its Compose edits at this boundary later.
Compose recreates services as needed, but the current worker does not promise zero-downtime replacement.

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
The current version is `updater.cairn_version` and must match `cairn/v.mod`.
