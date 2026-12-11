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
	app_row := json2.decode[[]json2.Any]('["app1","demo","","2026","2026"]', json2.DecoderOptions{})!
	app := app_from_row(app_row)!
	assert app.uid == 'app1'
	assert app.name == 'demo'
	service_row := json2.decode[[]json2.Any]('["svc1","app1","web","nginx",1,"running","2026","2026"]',
		json2.DecoderOptions{})!
	service := service_from_row(service_row)!
	assert service.uid == 'svc1'
	assert service.app_uid == 'app1'
	assert service.rolling
	deployment_row := json2.decode[[]json2.Any]('["dep1","app1","svc1","nginx","succeeded","","2026","2026"]',
		json2.DecoderOptions{})!
	deployment := deployment_from_row(deployment_row)!
	assert deployment.uid == 'dep1'
	assert deployment.app_uid == 'app1'
	assert deployment.service_uid == 'svc1'
	assert deployment.status == .succeeded
}
