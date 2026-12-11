# DB

Cairn stores state in rqlite and talks to it over the HTTP API.
`Client.init()` creates the migration table and applies any pending schema migrations.

## Tables

- `apps`: a deployed application and its compose source.
- `services`: services parsed from an app's compose file.
- `deployments`: rollout history for a service.
- `schema_migrations`: applied schema versions.

`apps.name` is unique.
Service names are unique per app.
Deployments move from `pending` to `running`, then `succeeded` or `failed`.

## Tests

`db_test.v` covers request encoding and response parsing.
`schema_test.v` applies the migrations to an in-memory SQLite database and checks the resulting schema.
