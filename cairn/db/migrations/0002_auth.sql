CREATE TABLE IF NOT EXISTS users (
	uid TEXT NOT NULL PRIMARY KEY,
	team TEXT NOT NULL DEFAULT '',
	username TEXT NOT NULL UNIQUE,
	password_hash TEXT NOT NULL,
	is_admin INTEGER NOT NULL DEFAULT 0,
	created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
	updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE TABLE IF NOT EXISTS sessions (
	token_hash TEXT NOT NULL PRIMARY KEY,
	user_uid TEXT NOT NULL REFERENCES users(uid) ON DELETE CASCADE,
	created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
	expires_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sessions_user_uid ON sessions(user_uid);
CREATE INDEX IF NOT EXISTS idx_sessions_expires_at ON sessions(expires_at);
