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
	results := parse_execute_response(200, '{"results":[{"last_insert_id":42,"rows_affected":1}]}')!
	assert results.len == 1
	assert results[0].last_insert_id == 42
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
	rows := parse_query_response(200, '{"results":[{"columns":["id","name"],"types":["integer","text"],"values":[[1,"demo"],[2,"other"]]}]}')!
	assert rows.columns == ['id', 'name']
	assert rows.types == ['integer', 'text']
	assert rows.values.len == 2
	assert rows.values[0][0].int() == 1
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
