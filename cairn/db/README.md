# DB

- State lives in rqlite, reached over its HTTP API.
- `Client.init()` creates the migration table and applies pending migrations.

## Migrations

- SQL files in `migrations/`, embedded into the binary.
- Add a numbered `.sql` file and register it in `migrations()` in `migrations.v`.

## UIDs

- 26 characters, Crockford base32 minus `i`, `l`, `o`, `u` (128 bits).
- Generate with `new_uid()`.

## Tables

- `apps` - `uid`, unique `name`, `description`, Compose source, env content.
- `services` - `uid`, `app_uid`, non-unique `name`, image, rolling, desired state, routing fields.
- `deployments` - `uid`, `app_uid`, `service_uid`, image, action (`deploy`/`stop`/`restart`/`update`), status, timestamps.
- `network_samples` - traffic deltas per scope, raw/hour/day resolutions.
- `resource_samples`, `disk_samples` - CPU/memory and disk gauges per scope, raw/hour/day resolutions.
- `users` - `uid`, team, unique `username`, bcrypt hash, admin flag.
- `api_tokens` - `uid`, `name`, unique `token_hash`, comma-separated `permissions`.
- `sessions` - SHA-256 `token_hash`, `user_uid`, expiry.
- `schema_migrations` - applied versions.

Services created with an app start `stopped`.
