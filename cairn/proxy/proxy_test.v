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
	assert doc2.value('services.web.env_file').array().len == 1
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
	result := sync_entrypoints(static_path, ports_path, services)!
	assert result.changed
	assert result.recreate
	doc := yaml.parse_text(os.read_file(static_path)!)!
	assert doc.value('entryPoints.web.address').string() == ':80'
	assert doc.value('entryPoints.web.reusePort').string() == 'true'
	assert doc.value('entryPoints.web.transport.lifeCycle.graceTimeOut').string() == '30s'
	assert doc.value('entryPoints.web.transport.lifeCycle.requestAcceptGraceTimeout').string() == '10s'
	assert doc.value('entryPoints.dns-tcp.address').string() == ':5353'
	assert doc.value('entryPoints.dns-udp.address').string() == ':53/udp'
	assert doc.value('entryPoints.dns-udp.reusePort').string() == 'true'
	assert doc.value('providers.file.directory').string() == '/tmp/dynamic'
	override := os.read_file(ports_path)!
	assert override.contains('"53:53/udp"')
	assert override.contains('"5353:5353/tcp"')

	again := sync_entrypoints(static_path, ports_path, services)!
	assert !again.changed
	assert !again.recreate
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
	sync_entrypoints(static_path, ports_path, services) or {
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
	result := sync_entrypoints(static_path, ports_path, []db.Service{})!
	assert result.changed
	assert result.recreate
	assert os.exists(ports_path)
	doc := yaml.parse_text(os.read_file(static_path)!)!
	assert doc.value('entryPoints.web.reusePort').string() == 'true'
	assert doc.value('entryPoints.web.transport.lifeCycle.graceTimeOut').string() == '30s'

	again := sync_entrypoints(static_path, ports_path, []db.Service{})!
	assert !again.changed
	assert !again.recreate
}
