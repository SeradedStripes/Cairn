module db

import db.sqlite

fn test_migrations_create_schema() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	apply_migrations(mut conn)!
	assert table_exists(conn, 'apps')!
	assert table_exists(conn, 'services')!
	assert table_exists(conn, 'deployments')!
	assert table_exists(conn, 'schema_migrations')!
}

fn test_migration_file_is_embedded() {
	list := migrations()
	assert list.len == 1
	assert list[0].version == 1
	assert list[0].name == 'initial'
	assert list[0].source.contains('CREATE TABLE IF NOT EXISTS apps')
}

fn test_split_sql_statements() {
	source := 'CREATE TABLE a (id TEXT);\n' + "INSERT INTO a (id) VALUES ('semi;colon');\n" +
		'-- comment ; here\n' + "INSERT INTO a (id) VALUES ('it''s');\n" + '/* block ; comment */\n'
	statements := split_sql_statements(source)
	assert statements.len == 3
	assert statements[0] == 'CREATE TABLE a (id TEXT)'
	assert statements[1] == "INSERT INTO a (id) VALUES ('semi;colon')"
	assert statements[2] == "INSERT INTO a (id) VALUES ('it''s')"
}

fn test_schema_defaults() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	apply_migrations(mut conn)!
	conn.exec("INSERT INTO apps (uid, name, compose) VALUES ('app1', 'demo', 'services: {}')")!
	app := conn.exec_one("SELECT uid, name, compose, created_at FROM apps WHERE uid = 'app1'")!
	assert app.vals[0] == 'app1'
	assert app.vals[1] == 'demo'
	assert app.vals[2] == 'services: {}'
	assert app.vals[3] != ''
	conn.exec("INSERT INTO services (uid, app_uid, name, image, rolling) VALUES ('svc1', 'app1', 'web', 'nginx', 1)")!
	service := conn.exec_one("SELECT rolling, desired_state FROM services WHERE uid = 'svc1'")!
	assert service.vals[0] == '1'
	assert service.vals[1] == 'running'
	conn.exec("INSERT INTO deployments (uid, app_uid, service_uid, image) VALUES ('dep1', 'app1', 'svc1', 'nginx')")!
	deployment := conn.exec_one("SELECT status, error, finished_at FROM deployments WHERE uid = 'dep1'")!
	assert deployment.vals[0] == 'pending'
	assert deployment.vals[1] == ''
	assert deployment.vals[2] == ''
}

fn test_service_names_are_not_unique() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	apply_migrations(mut conn)!
	conn.exec("INSERT INTO apps (uid, name) VALUES ('app1', 'demo')")!
	conn.exec("INSERT INTO services (uid, app_uid, name) VALUES ('svc1', 'app1', 'web')")!
	conn.exec("INSERT INTO services (uid, app_uid, name) VALUES ('svc2', 'app1', 'web')")!
	count := conn.q_int("SELECT count(*) FROM services WHERE app_uid = 'app1' AND name = 'web'")!
	assert count == 2
}

fn test_app_names_are_unique() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	apply_migrations(mut conn)!
	conn.exec("INSERT INTO apps (uid, name) VALUES ('app1', 'demo')")!
	conn.exec("INSERT INTO apps (uid, name) VALUES ('app2', 'demo')")!
	count := conn.q_int("SELECT count(*) FROM apps WHERE name = 'demo'")!
	assert count == 1
}

fn apply_migrations(mut conn sqlite.DB) ! {
	for migration in migrations() {
		for stmt in split_sql_statements(migration.source) {
			conn.exec(stmt)!
		}
	}
}

fn table_exists(conn sqlite.DB, name string) !bool {
	count := conn.q_int("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = '${name}'")!
	return count > 0
}
