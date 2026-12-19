# Auth

- Disabled unless the `auth` feature flag is set.
- First visit to `/setup` creates the administrator when none exists.
- Passwords are bcrypt-hashed before storage.
- Later accounts are created from inside the app.

## Sessions

- Login sets a random 26-character token in the `cairn_session` cookie.
- Only the token's SHA-256 hash is stored.
- Sessions expire after `auth_session_ttl_hours` (default 168).
- Logout deletes the session row and expires the cookie.

## Config

- `flags.auth: true` enables auth.
- `auth_session_ttl_hours` or `CAIRN_AUTH_SESSION_TTL_HOURS` sets the lifetime.
