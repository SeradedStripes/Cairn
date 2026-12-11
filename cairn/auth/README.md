# Auth

Auth is disabled unless the `auth` feature flag is set.
When enabled, the web server requires a session for application pages.

## Setup

The first visit to `/setup` creates the administrator account when no administrator exists.
The password is hashed with bcrypt before it is stored.
Later accounts can be created from inside the app once that page exists.

## Sessions

Login returns a random 26 character token in the `cairn_session` cookie.
Only the SHA-256 hash of the token is stored in the `sessions` table.
Sessions expire after `auth_session_ttl_hours`, which defaults to 168 hours.
Logout deletes the session row and expires the cookie.

## Configuration

- Set `flags.auth` to `true` in the config file to enable auth.
- Set `auth_session_ttl_hours` in the config file or `CAIRN_AUTH_SESSION_TTL_HOURS` to change the session lifetime.

## Tests

`auth_test.v` uses an in-memory store to cover setup, hashing, login, expiry, logout, and cookies.
The rqlite-backed store is exercised end to end in CI.
