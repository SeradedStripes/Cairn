module db

const migrations_table = "CREATE TABLE IF NOT EXISTS schema_migrations (
	version INTEGER PRIMARY KEY,
	applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
)"

const migrations = [
	[
		"CREATE TABLE IF NOT EXISTS apps (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			name TEXT NOT NULL UNIQUE,
			compose TEXT NOT NULL DEFAULT '',
			created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
			updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
		)",
		"CREATE TABLE IF NOT EXISTS services (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			app_id INTEGER NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
			name TEXT NOT NULL,
			image TEXT NOT NULL DEFAULT '',
			rolling INTEGER NOT NULL DEFAULT 0,
			desired_state TEXT NOT NULL DEFAULT 'running',
			created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
			updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
			UNIQUE (app_id, name)
		)",
		"CREATE TABLE IF NOT EXISTS deployments (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			app_id INTEGER NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
			service_id INTEGER NOT NULL REFERENCES services(id) ON DELETE CASCADE,
			image TEXT NOT NULL DEFAULT '',
			status TEXT NOT NULL DEFAULT 'pending',
			error TEXT NOT NULL DEFAULT '',
			created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
			finished_at TEXT
		)",
		'CREATE INDEX IF NOT EXISTS idx_services_app_id ON services(app_id)',
		'CREATE INDEX IF NOT EXISTS idx_deployments_app_id ON deployments(app_id)',
		'CREATE INDEX IF NOT EXISTS idx_deployments_service_id ON deployments(service_id)',
	],
]
