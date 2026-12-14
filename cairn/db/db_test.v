module db

import x.json2

fn test_statement_encodes_params() {
	stmt := statement('INSERT INTO t (a, b) VALUES (?, ?)', [Param('x'), Param(7)])
	assert json2.encode([stmt]) == '[["INSERT INTO t (a, b) VALUES (?, ?)","x",7]]'
}

fn test_endpoint_adds_transaction_flag() {
	client := new('http://127.0.0.1:4001/')
	assert client.endpoint('query', false) == 'http://127.0.0.1:4001/db/query'
	assert client.endpoint('execute', true) == 'http://127.0.0.1:4001/db/execute?transaction=true'
}

fn test_parse_execute_response() {
	results := parse_execute_response(200, '{"results":[{"rows_affected":1}]}')!
	assert results.len == 1
	assert results[0].rows_affected == 1
}

fn test_parse_execute_error() {
	parse_execute_response(200, '{"results":[{"error":"constraint failed"}]}') or {
		assert '${err}'.contains('constraint failed')
		return
	}
	assert false, 'expected execute error'
}

fn test_parse_error_response() {
	parse_execute_response(400, '{"error":"bad request"}') or {
		assert '${err}'.contains('bad request')
		return
	}
	assert false, 'expected HTTP error'
}

fn test_parse_query_response() {
	rows := parse_query_response(200, '{"results":[{"columns":["uid","name"],"types":["text","text"],"values":[["app1","demo"],["app2","other"]]}]}')!
	assert rows.columns == ['uid', 'name']
	assert rows.types == ['text', 'text']
	assert rows.values.len == 2
	assert rows.values[0][0].str() == 'app1'
	assert rows.values[0][1].str() == 'demo'
}

fn test_parse_query_error() {
	parse_query_response(200, '{"results":[{"error":"no such table"}]}') or {
		assert '${err}'.contains('no such table')
		return
	}
	assert false, 'expected query error'
}

fn test_deployment_status_roundtrip() {
	for status in [DeploymentStatus.pending, .running, .succeeded, .failed] {
		assert deployment_status(status.str())! == status
	}
}

fn test_row_mapping_uses_uids() {
	app_row := json2.decode[[]json2.Any]('["app1","demo","A demo app","services: {}","2026","2026","FOO=bar"]', json2.DecoderOptions{})!
	app := app_from_row(app_row)!
	assert app.uid == 'app1'
	assert app.name == 'demo'
	assert app.description == 'A demo app'
	assert app.compose == 'services: {}'
	assert app.env == 'FOO=bar'
	service_row := json2.decode[[]json2.Any]('["svc1","app1","web","nginx",1,"running","2026","2026","example.test",8080,"dns-tcp:53","dns-udp:53",1]',
		json2.DecoderOptions{})!
	service := service_from_row(service_row)!
	assert service.uid == 'svc1'
	assert service.app_uid == 'app1'
	assert service.rolling
	assert service.http_host == 'example.test'
	assert service.http_port == 8080
	assert service.tcp_routes == 'dns-tcp:53'
	assert service.udp_routes == 'dns-udp:53'
	assert service.https
	deployment_row := json2.decode[[]json2.Any]('["dep1","app1","svc1","nginx","succeeded","","2026","2026","restart"]',
		json2.DecoderOptions{})!
	deployment := deployment_from_row(deployment_row)!
	assert deployment.uid == 'dep1'
	assert deployment.app_uid == 'app1'
	assert deployment.service_uid == 'svc1'
	assert deployment.status == .succeeded
	assert deployment.action == .restart
}

fn test_user_and_session_row_mapping() {
	user_row := json2.decode[[]json2.Any]('["user1","team1","admin","bcrypt-hash",1,"2026","2026"]',
		json2.DecoderOptions{})!
	user := user_from_row(user_row)!
	assert user.uid == 'user1'
	assert user.team == 'team1'
	assert user.username == 'admin'
	assert user.password_hash == 'bcrypt-hash'
	assert user.is_admin
	session_row := json2.decode[[]json2.Any]('["hash1","user1","2026","2030"]', json2.DecoderOptions{})!
	session := session_from_row(session_row)!
	assert session.token_hash == 'hash1'
	assert session.user_uid == 'user1'
	assert session.created_at == '2026'
	assert session.expires_at == '2030'
}

fn test_summary_row_mapping() {
	app_row := json2.decode[[]json2.Any]('["app1","demo","A demo app","", "2026","2026",3]', json2.DecoderOptions{})!
	app := app_summary_from_row(app_row)!
	assert app.uid == 'app1'
	assert app.name == 'demo'
	assert app.description == 'A demo app'
	assert app.compose == ''
	assert app.service_count == 3
	deployment_row := json2.decode[[]json2.Any]('["dep1","app1","demo","svc1","web","nginx","failed","boom","2026","2026"]',
		json2.DecoderOptions{})!
	deployment := deployment_summary_from_row(deployment_row)!
	assert deployment.uid == 'dep1'
	assert deployment.app_name == 'demo'
	assert deployment.service_name == 'web'
	assert deployment.status == .failed
	assert deployment.error == 'boom'
}

fn test_attribute_container_matches_uid_prefixes() {
	svc_app := {
		'abcdefghijklmnopqrstuvwx34': 'abcdefghijklmnopqrstuvwx12'
	}
	app_uids := {
		'abcdefghijklmnopqrstuvwx12': true
	}
	assert attribute_container('cairn-abcdefghijklmnopqrstuvwx34-dep1', svc_app, app_uids) == 'abcdefghijklmnopqrstuvwx12'
	assert attribute_container('cairn-abcdefghijklmnopqrstuvwx12-web-1', svc_app, app_uids) == 'abcdefghijklmnopqrstuvwx12'
	assert attribute_container('cairn-abcdefghijklmnopqrstuvwx12-my-svc-2', svc_app, app_uids) == 'abcdefghijklmnopqrstuvwx12'
	assert attribute_container('portainer', svc_app, app_uids) == ''
	assert attribute_container('cairn', svc_app, app_uids) == ''
}
