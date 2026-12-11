# Updater

The updater has two independent workers.
The app updater deploys queued application images.
The self updater updates the Cairn executable.

## App updater

The app updater polls for pending DB deployments every `updater_poll_seconds`.
It claims each row by changing its status from `pending` to `running` only when it is still pending.
It pulls the recorded image with nerdctl, starts a labeled container, and removes previous containers for that service after the new container starts.
It records `succeeded` or `failed` and stores an error message on failure.
The current service model only provides an image and a name, so this worker does not yet apply Compose ports, environment, volumes, or networks.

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
