module proxy

import db
import os
import time
import yaml

const compose_source = 'services:\n  web:\n    image: nginx\n    expose:\n      - "8080"\n    volumes:\n      - state:/var/lib/state\n    labels:\n      traefik.http.routers.web.rule: "Host(`example.test`)"\n      traefik.http.routers.web.entrypoints: websecure\n      traefik.http.routers.web.tls: "true"\n      traefik.http.routers.web.tls.certresolver: letsencrypt\nvolumes:\n  state: {}\n'

fn test_transform_adds_candidate_and_shared_networks() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	app := db.App{
		uid: 'app1'
	}
	service := db.Service{
		uid:       'svc1'
		app_uid:   'app1'
		name:      'web'
		rolling:   true
		http_host: 'example.test'
		http_port: 8080
	}
	deployment := db.Deployment{
		uid: 'dep1'
	}
	transformed := manager.transform(compose_source, app, service, deployment)!
	doc := yaml.parse_text(transformed)!
	labels := doc.value('services.web.labels').as_map()
	assert doc.value('services.web.container_name').string() == 'cairn-svc1-dep1'
	assert (labels['io.cairn.service'] or { yaml.null }).string() == 'svc1'
	assert (labels['traefik.docker.network'] or { yaml.null }).string() == 'cairn-traefik'
	assert doc.value('services.web.networks.cairn_app_app1') is yaml.Null
	assert doc.value('services.web.networks.cairn_proxy_svc1') is yaml.Null
	assert doc.value('networks.cairn_app_app1.name').string() == 'cairn-app-app1'
	assert doc.value('networks.cairn_proxy_svc1.name').string() == 'cairn-traefik'
	assert doc.value('volumes.state.name').string() == 'cairn-app-app1-state'
	routes := manager.routes(service)!
	assert routes.http_host == 'example.test'
	assert routes.http_port == 8080
	assert routes.tcp.len == 0
	assert routes.udp.len == 0
}

fn test_transform_routed_non_rolling_joins_proxy_network_without_candidate() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	service := db.Service{
		uid:        'svc1'
		app_uid:    'app1'
		name:       'web'
		rolling:    false
		tcp_routes: 'dns-tcp:53'
		udp_routes: 'dns-udp:5353'
	}
	deployment := db.Deployment{
		uid: 'dep1'
	}
	transformed := manager.transform(compose_source, db.App{
		uid: 'app1'
	}, service, deployment)!
	doc := yaml.parse_text(transformed)!
	labels := doc.value('services.web.labels').as_map()
	assert doc.value('services.web.container_name') is yaml.Null
	assert (labels['io.cairn.service'] or { yaml.null }).string() == 'svc1'
	assert (labels['io.cairn.deployment'] or { yaml.null }) is yaml.Null
	assert (labels['traefik.docker.network'] or { yaml.null }).string() == 'cairn-traefik'
	assert doc.value('services.web.networks.cairn_app_app1') is yaml.Null
	assert doc.value('services.web.networks.cairn_proxy_svc1') is yaml.Null
	assert doc.value('networks.cairn_proxy_svc1.name').string() == 'cairn-traefik'
	routes := manager.routes(service)!
	assert routes.http_host == ''
	assert routes.tcp.len == 1 && routes.tcp[0].entrypoint == 'dns-tcp' && routes.tcp[0].port == 53
	assert routes.udp.len == 1 && routes.udp[0].entrypoint == 'dns-udp' && routes.udp[0].port == 5353
}

fn test_routes_non_rolling_without_routes_is_empty() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	routes := manager.routes(db.Service{
		uid:  'svc1'
		name: 'web'
	})!
	assert routes.http_host == ''
	assert routes.tcp.len == 0 && routes.udp.len == 0
}

fn test_transform_tor_only_service_joins_proxy_network_without_candidate() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	service := db.Service{
		uid:         'svc1'
		app_uid:     'app1'
		name:        'web'
		tor_enabled: true
		tor_port:    25565
	}
	transformed := manager.transform(compose_source, db.App{
		uid: 'app1'
	}, service, db.Deployment{ uid: 'dep1' })!
	doc := yaml.parse_text(transformed)!
	labels := doc.value('services.web.labels').as_map()
	assert doc.value('services.web.container_name') is yaml.Null
	assert (labels['io.cairn.service'] or { yaml.null }).string() == 'svc1'
	assert doc.value('services.web.networks.cairn_proxy_svc1') is yaml.Null
	assert doc.value('networks.cairn_proxy_svc1.name').string() == 'cairn-traefik'
}

fn test_transform_preserves_non_rolling_compose() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	service := db.Service{
		name: 'web'
	}
	deployment := db.Deployment{}
	transformed := manager.transform(compose_source, db.App{
		uid: 'app1'
	}, service, deployment)!
	doc := yaml.parse_text(transformed)!
	assert doc.value('services.web.image').string() == 'nginx'
	assert doc.value('services.web.networks.cairn_app_app1') is yaml.Null
	assert doc.value('networks.cairn_app_app1.name').string() == 'cairn-app-app1'
}

fn test_transform_builds_minimal_compose_for_empty_app_source() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	transformed := manager.transform('', db.App{
		uid: 'app1'
	}, db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
		image:   'nginx'
	}, db.Deployment{})!
	doc := yaml.parse_text(transformed)!
	assert doc.value('services.web.image').string() == 'nginx'
	assert doc.value('services.web.networks.cairn_app_app1') is yaml.Null
}

fn test_transform_rejects_host_published_ports_for_rolling_route() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	service := db.Service{
		uid:       'svc1'
		name:      'web'
		rolling:   true
		http_host: 'example.test'
		http_port: 8080
	}
	source := compose_source.replace('    expose:', '    ports:\n      - "8080:8080"\n    expose:')
	manager.transform(source, db.App{}, service, db.Deployment{}) or {
		assert err.str().contains('cannot publish host ports')
		return
	}
	assert false, 'expected a published port to be rejected'
}

fn test_rolling_route_requires_settings_routing() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	service := db.Service{
		uid:     'svc1'
		name:    'web'
		rolling: true
	}
	source := 'services:\n  web:\n    image: nginx\n    expose: ["8080"]\n    labels:\n      traefik.http.routers.web.rule: "Host(`example.test`)"\n'
	manager.transform(source, db.App{}, service, db.Deployment{}) or {
		assert err.str().contains('routing configured in Settings')
		return
	}
	assert false, 'expected settings routing to be required'
}

fn test_publish_atomically_writes_traefik_dynamic_config() {
	dynamic_dir := os.join_path(os.temp_dir(), 'cairn-traefik-test-${os.getpid()}-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(dynamic_dir) or {}
	}
	manager := new(dynamic_dir, 'cairn-traefik', true)
	routes := ServiceRoutes{
		uid:       'svc1'
		http_host: 'example.test'
		http_port: 8080
		tcp:       [PortRoute{ entrypoint: 'dns-tcp', port: 53 }]
		udp:       [PortRoute{ entrypoint: 'dns-udp', port: 5353 }]
	}
	manager.publish(routes, 'cairn-svc1-dep1')!
	manager.publish(routes, 'cairn-svc1-dep2')!
	content := os.read_file(os.join_path(dynamic_dir, 'cairn-svc1.yaml'))!
	config_doc := yaml.parse_text(content)!
	assert content.contains('Host(`example.test`)')
	assert content.contains('http://cairn-svc1-dep2:8080')
	assert !content.contains('cairn-svc1-dep1')
	assert content.contains('dns-tcp')
	assert content.contains('HostSNI(`*`)')
	assert content.contains('cairn-svc1-dep2:53')
	assert content.contains('dns-udp')
	assert content.contains('cairn-svc1-dep2:5353')
	assert config_doc.value('http.routers.cairn-svc1.rule').string() == 'Host(`example.test`)'
	assert config_doc.value('tcp.routers.cairn-svc1-tcp-0.rule').string() == 'HostSNI(`*`)'
	assert config_doc.value('udp.routers.cairn-svc1-udp-0.service').string() == 'cairn-svc1-udp-0'

	manager.unpublish('svc1')!
	assert !os.exists(os.join_path(dynamic_dir, 'cairn-svc1.yaml'))
}

fn test_transform_injects_app_env_file() {
	mut manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	manager.data_dir = '/tmp/cairn-data'
	app := db.App{
		uid: 'app1'
		env: 'FOO=bar\n'
	}
	service := db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
	}
	transformed := manager.transform('services:\n  web:\n    image: nginx\n', app, service,
		db.Deployment{})!
	doc := yaml.parse_text(transformed)!
	entries := doc.value('services.web.env_file').array()
	assert entries.len == 1
	assert entries[0].string() == '/tmp/cairn-data/apps/app1/.env'

	with_existing := manager.transform('services:\n  web:\n    image: nginx\n    env_file:\n      - .env\n',
		app, service, db.Deployment{})!
	doc2 := yaml.parse_text(with_existing)!
	entries2 := doc2.value('services.web.env_file').array()
	assert entries2.len == 1
	// Compose env_file is stripped; only Cairn's absolute entry remains.
	assert entries2[0].string() == '/tmp/cairn-data/apps/app1/.env'

	// Without Cairn env content, Compose env_file is stripped entirely
	// so a missing or relative reference can never fail the deploy.
	empty_app := db.App{
		uid: 'app1'
	}
	no_env := manager.transform('services:\n  web:\n    image: nginx\n    env_file:\n      - .env\n',
		empty_app, service, db.Deployment{})!
	doc3 := yaml.parse_text(no_env)!
	assert doc3.value('services.web.env_file') is yaml.Null

	without_env := manager.transform('services:\n  web:\n    image: nginx\n', empty_app, service,
		db.Deployment{})!
	doc4 := yaml.parse_text(without_env)!
	assert doc4.value('services.web.env_file') is yaml.Null
}

fn test_https_route_requires_acme_email_and_publishes_websecure() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik', true)
	service := db.Service{
		uid:       'svc1'
		name:      'web'
		rolling:   true
		http_host: 'example.test'
		http_port: 8080
		https:     true
	}
	source := 'services:\n  web:\n    image: nginx\n'
	manager.transform(source, db.App{ uid: 'app1' }, service, db.Deployment{}) or {
		assert err.str().contains('LetsEncrypt email')
		assert true
		return
	}
	assert false, 'expected HTTPS without an email to be rejected'
}

fn test_publish_https_route_uses_websecure_with_cert_resolver() {
	dynamic_dir := os.join_path(os.temp_dir(), 'cairn-https-test-${os.getpid()}-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(dynamic_dir) or {}
	}
	mut manager := new(dynamic_dir, 'cairn-traefik', true)
	manager.acme_enabled = true
	routes := ServiceRoutes{
		uid:       'svc1'
		http_host: 'example.test'
		http_port: 8080
		https:     true
	}
	manager.publish(routes, '10.0.0.9')!
	content := os.read_file(os.join_path(dynamic_dir, 'cairn-svc1.yaml'))!
	assert content.contains('websecure')
	assert content.contains('letsencrypt')
	assert content.contains('http://10.0.0.9:8080')
	// Plain HTTP must redirect to HTTPS once the secure router exists.
	assert content.contains('redirectScheme')
	assert content.contains('"scheme": "https"')
	assert content.contains('"permanent": true')
	assert content.contains('middlewares')
}

fn test_publish_http_route_has_no_redirect() {
	dynamic_dir := os.join_path(os.temp_dir(), 'cairn-http-test-${os.getpid()}-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(dynamic_dir) or {}
	}
	mut manager := new(dynamic_dir, 'cairn-traefik', true)
	manager.acme_enabled = true
	routes := ServiceRoutes{
		uid:       'svc2'
		http_host: 'plain.test'
		http_port: 8080
	}
	manager.publish(routes, '10.0.0.10')!
	content := os.read_file(os.join_path(dynamic_dir, 'cairn-svc2.yaml'))!
	assert !content.contains('redirectScheme')
	assert !content.contains('websecure')
}

fn test_parse_port_routes_rejects_bad_lines() {
	routes := parse_port_routes('# comment\n\ndns-tcp:53\n', 'TCP')!
	assert routes.len == 1
	assert routes[0].entrypoint == 'dns-tcp'
	assert routes[0].port == 53

	parse_port_routes('dns-tcp', 'TCP') or {
		assert err.str().contains('invalid TCP route')
		parse_port_routes('dns-tcp:70000', 'TCP') or {
			assert err.str().contains('invalid TCP route')
			parse_port_routes('dns-tcp:53\ndns-tcp:54', 'TCP') or {
				assert err.str().contains('duplicate TCP route')
				return
			}
			assert false, 'expected duplicate entrypoint to be rejected'
		}
		assert false, 'expected out of range port to be rejected'
	}
	assert false, 'expected malformed route to be rejected'
}

fn test_sync_entrypoints_adds_missing_and_preserves_existing() {
	dir := os.join_path(os.temp_dir(), 'cairn-static-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	static_path := os.join_path(dir, 'traefik.yml')
	ports_path := os.join_path(dir, 'ports.yaml')
	os.write_file(static_path, 'entryPoints:\n  web:\n    address: ":80"\n  dns-tcp:\n    address: ":5353"\nproviders:\n  file:\n    directory: /tmp/dynamic\n')!
	services := [db.Service{
		uid:        'svc1'
		name:       'dns'
		rolling:    true
		tcp_routes: 'dns-tcp:53'
		udp_routes: 'dns-udp:53'
	}]
	result := sync_entrypoints(static_path, ports_path, services, '', [])!
	assert result.changed
	assert result.recreate
	doc := yaml.parse_text(os.read_file(static_path)!)!
	assert doc.value('entryPoints.web.address').string() == ':80'
	assert doc.value('entryPoints.web.reusePort').string() == 'true'
	assert doc.value('entryPoints.web.http.aliasHeadersStrategy').string() == 'delete'
	assert doc.value('entryPoints.web.http.encodedCharacters.allowEncodedNullCharacter').string() == 'false'
	assert doc.value('entryPoints.web.http.encodedCharacters.allowEncodedSlash').string() == 'true'
	assert doc.value('entryPoints.web.transport.lifeCycle.graceTimeOut').string() == '30s'
	assert doc.value('entryPoints.web.transport.lifeCycle.requestAcceptGraceTimeout').string() == '10s'
	assert doc.value('entryPoints.dns-tcp.address').string() == ':5353'
	assert doc.value('entryPoints.dns-udp.address').string() == ':53/udp'
	assert doc.value('entryPoints.dns-udp.reusePort').string() == 'true'
	assert doc.value('providers.file.directory').string() == '/tmp/dynamic'
	override := os.read_file(ports_path)!
	assert override.contains('ports: !reset []')
	assert override.contains('networks: !reset []')
	assert override.contains('target: /etc/traefik/state')

	again := sync_entrypoints(static_path, ports_path, services, '', [])!
	assert !again.changed
	assert !again.recreate
}

fn test_sync_entrypoints_for_non_rolling_service() {
	dir := os.join_path(os.temp_dir(), 'cairn-static-nonrolling-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	static_path := os.join_path(dir, 'traefik.yml')
	ports_path := os.join_path(dir, 'ports.yaml')
	os.write_file(static_path, 'entryPoints:\n  web:\n    address: ":80"\n')!
	services := [db.Service{
		uid:        'svc1'
		name:       'dns'
		rolling:    false
		udp_routes: 'dns-udp:53'
	}]
	result := sync_entrypoints(static_path, ports_path, services, '', [])!
	assert result.changed && result.recreate
	doc := yaml.parse_text(os.read_file(static_path)!)!
	assert doc.value('entryPoints.dns-udp.address').string() == ':53/udp'
}

fn test_sync_entrypoints_rejects_listen_conflict_without_writing() {
	dir := os.join_path(os.temp_dir(), 'cairn-static-conflict-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	static_path := os.join_path(dir, 'traefik.yml')
	ports_path := os.join_path(dir, 'ports.yaml')
	original := 'entryPoints:\n  web:\n    address: ":80"\n'
	os.write_file(static_path, original)!
	services := [db.Service{
		uid:        'svc1'
		name:       'web'
		rolling:    true
		tcp_routes: 'other-tcp:80'
	}]
	sync_entrypoints(static_path, ports_path, services, '', []) or {
		assert err.str().contains('both listen on')
		assert os.read_file(static_path)! == original
		assert !os.exists(ports_path)
		return
	}
	assert false, 'expected listen conflict to be rejected'
}

fn test_sync_entrypoints_applies_defaults_without_routes() {
	dir := os.join_path(os.temp_dir(), 'cairn-static-defaults-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	static_path := os.join_path(dir, 'traefik.yml')
	ports_path := os.join_path(dir, 'ports.yaml')
	os.write_file(static_path, 'entryPoints:\n  web:\n    address: ":80"\n')!
	result := sync_entrypoints(static_path, ports_path, []db.Service{}, '', [])!
	assert result.changed
	assert result.recreate
	assert os.exists(ports_path)
	doc := yaml.parse_text(os.read_file(static_path)!)!
	assert doc.value('entryPoints.web.reusePort').string() == 'true'
	assert doc.value('entryPoints.web.http.aliasHeadersStrategy').string() == 'delete'
	assert doc.value('entryPoints.web.http.encodedCharacters.allowEncodedNullCharacter').string() == 'false'
	assert doc.value('entryPoints.web.http.encodedCharacters.allowEncodedSlash').string() == 'true'
	assert doc.value('entryPoints.web.transport.lifeCycle.graceTimeOut').string() == '30s'

	again := sync_entrypoints(static_path, ports_path, []db.Service{}, '', [])!
	assert !again.changed
	assert !again.recreate
}

fn test_sync_entrypoints_maintains_acme_resolver() {
	dir := os.join_path(os.temp_dir(), 'cairn-acme-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	static_path := os.join_path(dir, 'traefik.yml')
	ports_path := os.join_path(dir, 'ports.yaml')
	os.write_file(static_path, 'entryPoints:\n  web:\n    address: ":80"\n  websecure:\n    address: ":443"\n')!
	result := sync_entrypoints(static_path, ports_path, []db.Service{}, 'admin@example.org', [])!
	assert result.changed
	doc := yaml.parse_text(os.read_file(static_path)!)!
	assert doc.value('certificatesResolvers.letsencrypt.acme.email').string() == 'admin@example.org'
	assert doc.value('certificatesResolvers.letsencrypt.acme.storage').string().contains('acme.json')
	assert doc.value('certificatesResolvers.letsencrypt.acme.httpChallenge.entryPoint').string() == 'web'

	again := sync_entrypoints(static_path, ports_path, []db.Service{}, 'admin@example.org', [])!
	assert !again.changed

	removed := sync_entrypoints(static_path, ports_path, []db.Service{}, '', [])!
	assert removed.changed
	doc2 := yaml.parse_text(os.read_file(static_path)!)!
	assert doc2.value('certificatesResolvers.letsencrypt.acme.email') is yaml.Null
}

fn test_sync_entrypoints_applies_custom_entrypoints() {
	dir := os.join_path(os.temp_dir(), 'cairn-custom-ep-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	static_path := os.join_path(dir, 'traefik.yml')
	ports_path := os.join_path(dir, 'ports.yaml')
	os.write_file(static_path, 'entryPoints:\n  web:\n    address: ":80"\n')!
	custom := [db.TraefikEntrypoint{ name: 'dns-udp', address: ':5353/udp' }]
	result := sync_entrypoints(static_path, ports_path, []db.Service{}, '', custom)!
	assert result.changed
	assert result.recreate
	doc := yaml.parse_text(os.read_file(static_path)!)!
	assert doc.value('entryPoints.dns-udp.address').string() == ':5353/udp'
	assert doc.value('entryPoints.dns-udp.reusePort').string() == 'true'
	assert !os.read_file(ports_path)!.contains('5353:')
	assert os.read_file(ports_path)!.contains('target: /etc/traefik/state')
	assert os.read_file(ports_path)!.contains('network_mode: host')

	changed := [db.TraefikEntrypoint{ name: 'dns-udp', address: ':5354/udp' }]
	updated := sync_entrypoints(static_path, ports_path, []db.Service{}, '', changed)!
	assert updated.changed
	doc2 := yaml.parse_text(os.read_file(static_path)!)!
	assert doc2.value('entryPoints.dns-udp.address').string() == ':5354/udp'
}
