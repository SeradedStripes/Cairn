# DB

Cairn stores state in rqlite and talks to it over the HTTP API.
`Client.init()` creates the migration table and applies any pending migrations.

## Migrations

SQL migrations live in `migrations/` and are embedded into the binary.
Add a numbered `.sql` file and register it in the `migrations()` list in `migrations.v`.

## UIDs

Rows are identified by a UID.
A UID is 26 characters of Crockford base32, excluding `i`, `l`, `o`, and `u`, giving 128 bits of randomness.
Generate one with `new_uid()`.

## Tables

- `apps`: `uid`, unique `name`, optional `description`, the compose source, and the env content.
- `services`: `uid`, `app_uid`, a `name` that is not unique, image, rolling flag, desired state, and optional HTTP/TCP/UDP routing fields.
Services created with an app start with `desired_state` set to `stopped`.
- `resource_samples` and `disk_samples`: gauge history for resource and disk charts, with raw/hour/day resolutions.
- `deployments`: `uid`, `app_uid`, `service_uid`, image, action (`deploy`, `stop`, `restart`, or `update`), status, and timestamps.
- `users`: `uid`, team group, unique `username`, bcrypt `password_hash`, and admin flag.
- `sessions`: SHA-256 `token_hash`, `user_uid`, and expiry.
- `schema_migrations`: applied schema versions.

## Tests

`db_test.v` covers request encoding, response parsing, and row mapping.
`uid_test.v` checks the UID alphabet, length, and uniqueness.
`schema_test.v` applies the embedded migrations to an in-memory SQLite database and checks the resulting schema.
