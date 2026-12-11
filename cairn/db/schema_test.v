module db

import db.sqlite

fn test_migrations_create_schema() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	for stmt in migrations[0] {
		conn.exec(stmt)!
	}
	assert table_exists(conn, 'apps')!
	assert table_exists(conn, 'services')!
	assert table_exists(conn, 'deployments')!
	assert table_exists(conn, 'schema_migrations')!
}

fn test_schema_defaults() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	for stmt in migrations[0] {
		conn.exec(stmt)!
	}
	conn.exec("INSERT INTO apps (name, compose) VALUES ('demo', 'services: {}')")!
	app := conn.exec_one("SELECT id, name, compose, created_at FROM apps WHERE name = 'demo'")!
	assert app.vals[0] == '1'
	assert app.vals[1] == 'demo'
	assert app.vals[2] == 'services: {}'
	assert app.vals[3] != ''
	conn.exec("INSERT INTO services (app_id, name, image, rolling) VALUES (1, 'web', 'nginx', 1)")!
	service := conn.exec_one("SELECT rolling, desired_state FROM services WHERE name = 'web'")!
	assert service.vals[0] == '1'
	assert service.vals[1] == 'running'
	conn.exec("INSERT INTO deployments (app_id, service_id, image) VALUES (1, 1, 'nginx')")!
	deployment := conn.exec_one('SELECT status, error, finished_at FROM deployments')!
	assert deployment.vals[0] == 'pending'
	assert deployment.vals[1] == ''
	assert deployment.vals[2] == ''
}

fn test_service_name_is_unique_per_app() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	for stmt in migrations[0] {
		conn.exec(stmt)!
	}
	conn.exec("INSERT INTO apps (name) VALUES ('demo')")!
	conn.exec("INSERT INTO services (app_id, name) VALUES (1, 'web')")!
	conn.exec("INSERT INTO services (app_id, name) VALUES (1, 'web')")!
	count := conn.q_int("SELECT count(*) FROM services WHERE app_id = 1 AND name = 'web'")!
	assert count == 1
}

fn table_exists(conn sqlite.DB, name string) !bool {
	count := conn.q_int("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = '${name}'")!
	return count > 0
}
