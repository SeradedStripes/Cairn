module proxy

import db
import os
import time
import yaml

const compose_source = 'services:\n  web:\n    image: nginx\n    expose:\n      - "8080"\n    volumes:\n      - state:/var/lib/state\n    labels:\n      traefik.http.routers.web.rule: "Host(`example.test`)"\n      traefik.http.routers.web.entrypoints: websecure\n      traefik.http.routers.web.tls: "true"\n      traefik.http.routers.web.tls.certresolver: letsencrypt\nvolumes:\n  state: {}\n'

fn test_transform_adds_candidate_and_shared_networks() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik')
	app := db.App{
		uid: 'app1'
	}
	service := db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
		rolling: true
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
	route := manager.route(transformed, service)!
	assert route.rule == 'Host(`example.test`)'
	assert route.port == 8080
	assert route.entrypoints == ['websecure']
	assert route.tls
	assert route.tls_resolver == 'letsencrypt'
}

fn test_transform_preserves_non_rolling_compose() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik')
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
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik')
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
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik')
	service := db.Service{
		uid:     'svc1'
		name:    'web'
		rolling: true
	}
	source := compose_source.replace('    expose:', '    ports:\n      - "8080:8080"\n    expose:')
	manager.transform(source, db.App{}, service, db.Deployment{}) or {
		assert err.str().contains('cannot publish host ports')
		return
	}
	assert false, 'expected a published port to be rejected'
}

fn test_rolling_route_requires_host_rule() {
	manager := new('/tmp/traefik-dynamic', 'cairn-traefik')
	service := db.Service{
		uid:     'svc1'
		name:    'web'
		rolling: true
	}
	source := 'services:\n  web:\n    image: nginx\n    expose: ["8080"]\n'
	manager.transform(source, db.App{}, service, db.Deployment{}) or {
		assert err.str().contains('traefik.http.routers')
		return
	}
	assert false, 'expected route rule to be required'
}

fn test_publish_atomically_writes_traefik_dynamic_config() {
	dynamic_dir := os.join_path(os.temp_dir(), 'cairn-traefik-test-${os.getpid()}-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(dynamic_dir) or {}
	}
	manager := new(dynamic_dir, 'cairn-traefik')
	route := Route{
		uid:         'svc1'
		rule:        'Host(`example.test`)'
		port:        8080
		scheme:      'https'
		entrypoints: ['websecure']
		tls:         true
	}
	manager.publish(route, 'cairn-svc1-dep1')!
	manager.publish(route, 'cairn-svc1-dep2')!
	content := os.read_file(os.join_path(dynamic_dir, 'cairn-svc1.yaml'))!
	config_doc := yaml.parse_text(content)!
	assert content.contains('Host(`example.test`)')
	assert content.contains('https://cairn-svc1-dep2:8080')
	assert !content.contains('https://cairn-svc1-dep1:8080')
	assert content.contains('websecure')
	assert config_doc.value('http.routers.cairn-svc1.rule').string() == 'Host(`example.test`)'
	assert config_doc.value('http.routers.cairn-svc1.tls').as_map().len == 0
}
