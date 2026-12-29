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
	assert table_exists(conn, 'users')!
	assert table_exists(conn, 'sessions')!
	assert table_exists(conn, 'schema_migrations')!
	assert table_exists(conn, 'settings')!
	assert table_exists(conn, 'traefik_entrypoints')!
	assert table_exists(conn, 'network_samples')!
	assert table_exists(conn, 'resource_samples')!
	assert table_exists(conn, 'disk_samples')!
	assert table_exists(conn, 'api_tokens')!
	assert table_exists(conn, 'onion_identities')!
}

fn test_migration_files_are_embedded() {
	list := migrations()
	assert list.len == 11
	assert list[0].version == 1
	assert list[0].name == 'initial'
	assert list[0].source.contains('CREATE TABLE IF NOT EXISTS apps')
	assert list[1].version == 2
	assert list[1].name == 'auth'
	assert list[1].source.contains('CREATE TABLE IF NOT EXISTS users')
	assert list[1].source.contains('CREATE TABLE IF NOT EXISTS sessions')
	assert list[2].version == 3
	assert list[2].name == 'app_description'
	assert list[2].source.contains('ADD COLUMN description')
	assert list[3].version == 4
	assert list[3].name == 'service_routing'
	assert list[3].source.contains('ADD COLUMN http_host')
	assert list[3].source.contains('ADD COLUMN action')
	assert list[4].version == 5
	assert list[4].name == 'app_env'
	assert list[4].source.contains('ADD COLUMN env')
	assert list[5].version == 6
	assert list[5].name == 'service_https'
	assert list[5].source.contains('ADD COLUMN https')
	assert list[5].source.contains('CREATE TABLE IF NOT EXISTS settings')
	assert list[6].version == 7
	assert list[6].name == 'traefik_entrypoints'
	assert list[6].source.contains('CREATE TABLE IF NOT EXISTS traefik_entrypoints')
	assert list[7].version == 8
	assert list[7].name == 'network_samples'
	assert list[7].source.contains('CREATE TABLE IF NOT EXISTS network_samples')
	assert list[8].version == 9
	assert list[8].name == 'history_samples'
	assert list[8].source.contains('CREATE TABLE IF NOT EXISTS resource_samples')
	assert list[8].source.contains('CREATE TABLE IF NOT EXISTS disk_samples')
	assert list[9].version == 10
	assert list[9].name == 'api_tokens'
	assert list[9].source.contains('CREATE TABLE IF NOT EXISTS api_tokens')
	assert list[10].version == 11
	assert list[10].name == 'tor'
	assert list[10].source.contains('ADD COLUMN tor_enabled')
	assert list[10].source.contains('ADD COLUMN tor_port')
	assert list[10].source.contains('CREATE TABLE IF NOT EXISTS onion_identities')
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
	app := conn.exec_one("SELECT uid, name, description, compose, created_at FROM apps WHERE uid = 'app1'")!
	assert app.vals[0] == 'app1'
	assert app.vals[1] == 'demo'
	assert app.vals[2] == ''
	assert app.vals[3] == 'services: {}'
	assert app.vals[4] != ''
	conn.exec("INSERT INTO services (uid, app_uid, name, image, rolling) VALUES ('svc1', 'app1', 'web', 'nginx', 1)")!
	service := conn.exec_one("SELECT rolling, desired_state, http_host, http_port, tcp_routes, udp_routes FROM services WHERE uid = 'svc1'")!
	assert service.vals[0] == '1'
	assert service.vals[1] == 'running'
	assert service.vals[2] == ''
	assert service.vals[3] == '0'
	assert service.vals[4] == ''
	assert service.vals[5] == ''
	conn.exec("INSERT INTO deployments (uid, app_uid, service_uid, image) VALUES ('dep1', 'app1', 'svc1', 'nginx')")!
	deployment := conn.exec_one("SELECT status, error, finished_at FROM deployments WHERE uid = 'dep1'")!
	assert deployment.vals[0] == 'pending'
	assert deployment.vals[1] == ''
	assert deployment.vals[2] == ''
	action := conn.exec_one("SELECT action FROM deployments WHERE uid = 'dep1'")!
	assert action.vals[0] == 'deploy'
	conn.exec("INSERT INTO users (uid, username, password_hash) VALUES ('user1', 'admin', 'hash')")!
	user := conn.exec_one("SELECT team, is_admin, created_at, updated_at FROM users WHERE uid = 'user1'")!
	assert user.vals[0] == ''
	assert user.vals[1] == '0'
	assert user.vals[2] != ''
	assert user.vals[3] != ''
	conn.exec("INSERT INTO sessions (token_hash, user_uid, expires_at) VALUES ('hash1', 'user1', '2030-01-01T00:00:00.000Z')")!
	session := conn.exec_one("SELECT created_at, expires_at FROM sessions WHERE token_hash = 'hash1'")!
	assert session.vals[0] != ''
	assert session.vals[1] == '2030-01-01T00:00:00.000Z'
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
	conn.exec("INSERT INTO apps (uid, name) VALUES ('app2', 'demo')") or {
		assert err.str().contains('UNIQUE constraint failed')
		return
	}
	assert false, 'expected app name uniqueness constraint'
	count := conn.q_int("SELECT count(*) FROM apps WHERE name = 'demo'")!
	assert count == 1
}

fn test_usernames_are_unique() {
	mut conn := sqlite.connect(':memory:')!
	defer {
		conn.close() or {}
	}
	conn.exec(migrations_table)!
	apply_migrations(mut conn)!
	conn.exec("INSERT INTO users (uid, username, password_hash) VALUES ('user1', 'admin', 'hash')")!
	conn.exec("INSERT INTO users (uid, username, password_hash) VALUES ('user2', 'admin', 'hash')") or {
		assert err.str().contains('UNIQUE constraint failed')
		return
	}
	assert false, 'expected username uniqueness constraint'
	count := conn.q_int("SELECT count(*) FROM users WHERE username = 'admin'")!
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
