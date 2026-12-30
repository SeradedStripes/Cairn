module db

import crypto.ed25519
import encoding.base64
import encoding.hex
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
	service_row := json2.decode[[]json2.Any]('["svc1","app1","web","nginx",1,"running","2026","2026","example.test",8080,"dns-tcp:53","dns-udp:53",1,1,"abc.onion"]',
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
	assert service.tor_enabled
	assert service.onion_host == 'abc.onion'
	deployment_row := json2.decode[[]json2.Any]('["dep1","app1","svc1","nginx","succeeded","","2026","2026","restart"]',
		json2.DecoderOptions{})!
	deployment := deployment_from_row(deployment_row)!
	assert deployment.uid == 'dep1'
	assert deployment.app_uid == 'app1'
	assert deployment.service_uid == 'svc1'
	assert deployment.status == .succeeded
	assert deployment.action == .restart
}

fn test_onion_hostname_from_rfc8032_vector() {
	seed := hex.decode('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60')!
	assert seed.len == 32
	private_key := ed25519.new_key_from_seed(seed)
	encoded := 'ED25519-V3:' + base64.encode(private_key)
	assert encoded == 'ED25519-V3:nWGxne/9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2DXWpgBgrEKt9VL/tPJZAc6DuFy89qmIyWvAhpo9wdRGg=='
	assert onion_hostname(encoded)! == '25njqamcweflpvkl73j4szahhihoc4xt3ktcgjnpaingr5yhkenl5sid.onion'
	pubkey := onion_public_key(encoded)!
	assert hex.encode(pubkey, hex.EncodeParams{}) == 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'
}

fn test_onion_tor_key_files_from_rfc8032_vector() {
	seed := hex.decode('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60')!
	private_key := ed25519.new_key_from_seed(seed)
	encoded := 'ED25519-V3:' + base64.encode(private_key)
	secret_file := onion_secret_key_file(encoded)!
	assert secret_file.len == 96
	assert secret_file[..29].bytestr() == '== ed25519v1-secret: type0 =='
	assert secret_file[29] == 0 && secret_file[30] == 0 && secret_file[31] == 0
	assert hex.encode(secret_file[32..], hex.EncodeParams{}) == '307c83864f2833cb427a2ef1c00a013cfdff2768d980c0a3a520f006904de94f9b4f0afe280b746a778684e75442502057b7473a03f08f96f5a38e9287e01f8f'
	public_file := onion_public_key_file(encoded)!
	assert public_file.len == 64
	assert public_file[..29].bytestr() == '== ed25519v1-public: type0 =='
	assert public_file[29] == 0 && public_file[30] == 0 && public_file[31] == 0
	assert hex.encode(public_file[32..], hex.EncodeParams{}) == 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'
}

fn test_generated_onion_identity_round_trips() {
	identity := generate_onion_identity('svc1')!
	assert identity.service_uid == 'svc1'
	assert identity.private_key.starts_with('ED25519-V3:')
	assert identity.hostname.ends_with('.onion') && identity.hostname.len == 62
	// The hostname must be reconstructable from the stored private key alone.
	// This is the property database restore relies on.
	assert onion_hostname(identity.private_key)! == identity.hostname
	// The stored key must be byte-identical to the key rebuilt from its own seed half.
	secret := base64.decode(identity.private_key['ED25519-V3:'.len..])
	assert secret.len == 64
	rebuilt := ed25519.new_key_from_seed(secret[..ed25519.seed_size])
	assert 'ED25519-V3:' + base64.encode(rebuilt) == identity.private_key
	mut pubkey := []u8{len: ed25519.public_key_size}
	copy(mut pubkey, secret[ed25519.seed_size..])
	assert onion_public_key(identity.private_key)! == pubkey
	assert onion_hostname_for_public_key(pubkey)! == identity.hostname
}

fn test_onion_hostname_rejects_malformed_keys() {
	onion_hostname('not-a-tor-key') or {
		assert err.str().contains('ED25519-V3')
		onion_hostname('ED25519-V3:aGVsbG8=') or {
			assert err.str().contains('bytes')
			return
		}
		assert false, 'expected short key to be rejected'
	}
	assert false, 'expected missing prefix to be rejected'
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
