CREATE TABLE IF NOT EXISTS apps (
	uid TEXT NOT NULL PRIMARY KEY,
	name TEXT NOT NULL UNIQUE,
	compose TEXT NOT NULL DEFAULT '',
	created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
	updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE TABLE IF NOT EXISTS services (
	uid TEXT NOT NULL PRIMARY KEY,
	app_uid TEXT NOT NULL REFERENCES apps(uid) ON DELETE CASCADE,
	name TEXT NOT NULL,
	image TEXT NOT NULL DEFAULT '',
	rolling INTEGER NOT NULL DEFAULT 0,
	desired_state TEXT NOT NULL DEFAULT 'running',
	created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
	updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);

CREATE TABLE IF NOT EXISTS deployments (
	uid TEXT NOT NULL PRIMARY KEY,
	app_uid TEXT NOT NULL REFERENCES apps(uid) ON DELETE CASCADE,
	service_uid TEXT NOT NULL REFERENCES services(uid) ON DELETE CASCADE,
	image TEXT NOT NULL DEFAULT '',
	status TEXT NOT NULL DEFAULT 'pending',
	error TEXT NOT NULL DEFAULT '',
	created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
	finished_at TEXT
);

CREATE INDEX IF NOT EXISTS idx_services_app_uid_name ON services(app_uid, name);
CREATE INDEX IF NOT EXISTS idx_deployments_app_uid ON deployments(app_uid);
CREATE INDEX IF NOT EXISTS idx_deployments_service_uid ON deployments(service_uid);
