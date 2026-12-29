ALTER TABLE services ADD COLUMN tor_enabled INTEGER NOT NULL DEFAULT 0;
ALTER TABLE services ADD COLUMN tor_port INTEGER NOT NULL DEFAULT 0;
CREATE TABLE IF NOT EXISTS onion_identities (
	service_uid TEXT NOT NULL PRIMARY KEY REFERENCES services(uid) ON DELETE CASCADE,
	private_key TEXT NOT NULL,
	hostname TEXT NOT NULL,
	created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
	updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);
