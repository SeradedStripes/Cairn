module updater

import db
import os
import proxy
import time

fn test_sync_traefik_entrypoints_recreates_only_on_change() {
	dir := os.join_path(os.temp_dir(), 'cairn-traefik-sync-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	static_path := os.join_path(dir, 'traefik.yml')
	ports_path := os.join_path(dir, 'ports.yaml')
	compose_path := os.join_path(dir, 'compose.yaml')
	env_path := os.join_path(dir, 'compose.env')
	log_path := os.join_path(dir, 'nerdctl.log')
	os.write_file(static_path, 'entryPoints:\n  web:\n    address: ":80"\n')!
	os.write_file(compose_path, 'services: {}\n')!
	os.write_file(env_path, 'TRAEFIK_IMAGE=cairn-traefik:ci\nTRAEFIK_CONFIG=/tmp/traefik.yml\nCAIRN_DATA_DIR=/tmp/cairn-data\n')!
	fake := os.join_path(dir, 'fake-nerdctl')
	os.write_file(fake, '#!/bin/sh\nprintf "%s\\n" "$@" >> "${log_path}"\nif [ "$3" = logs ]; then printf "Starting provider aggregator\\n"; fi\nif [ "$5" = "{{.HostConfig.NetworkMode}}" ]; then printf "host\\n"; fi\nexit 0\n')!
	os.chmod(fake, 0o755)!

	cfg := TraefikSyncConfig{
		enabled:        true
		static_path:    static_path
		ports_override: ports_path
		compose_file:   compose_path
		compose_env:    env_path
		nerdctl_bin:    fake
		socket:         '/tmp/containerd.sock'
	}
	services := [db.Service{
		uid:        'svc1'
		app_uid:    'app1'
		name:       'dns'
		rolling:    true
		tcp_routes: 'dns-tcp:53'
	}]
	changed := sync_traefik_entrypoints(cfg, services, '', [])!
	assert changed
	assert os.read_file(static_path)!.contains('dns-tcp')
	first_log := os.read_file(log_path)!
	assert first_log.contains('cairn-traefik-next')
	assert first_log.contains('rename')

	again := sync_traefik_entrypoints(cfg, services, '', [])!
	assert !again
	assert os.read_file(log_path)! == first_log
}

fn test_sync_traefik_entrypoints_skips_when_disabled() {
	cfg := TraefikSyncConfig{}
	assert sync_traefik_entrypoints(cfg, []db.Service{}, '', [])! == false
}

fn test_apply_self_route_publishes_and_removes() {
	dir := os.join_path(os.temp_dir(), 'cairn-self-route-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	mut manager := proxy.new(dir, 'cairn-traefik', true)
	manager.acme_enabled = true
	apply_self_route(mut manager, true, 'cairn.test', true, '', ':8080')!
	route_path := os.join_path(dir, 'cairn-self.yaml')
	content := os.read_file(route_path)!
	assert content.contains('Host(`cairn.test`)')
	assert content.contains('http://127.0.0.1:8080')
	assert content.contains('websecure')
	assert content.contains('redirectScheme')
	assert content.contains('letsencrypt')

	// Identical content is not rewritten, so Traefik does not reload.
	before := os.stat(route_path)!.mtime
	apply_self_route(mut manager, true, 'cairn.test', true, '', ':8080')!
	assert os.stat(route_path)!.mtime == before

	apply_self_route(mut manager, false, 'cairn.test', true, '', ':8080')!
	assert !os.exists(route_path)
}

fn test_apply_self_route_skips_invalid_input() {
	dir := os.join_path(os.temp_dir(), 'cairn-self-route-skip-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	mut manager := proxy.new(dir, 'cairn-traefik', true)
	apply_self_route(mut manager, true, '', false, '', ':8080')!
	assert !os.exists(os.join_path(dir, 'cairn-self.yaml'))
	apply_self_route(mut manager, true, 'cairn.test', false, '', ':not-a-port')!
	assert !os.exists(os.join_path(dir, 'cairn-self.yaml'))
}

struct TargetCase {
	addr string
	host string
	port int
}

fn test_self_route_target_parsing() {
	cases := [
		TargetCase{ addr: ':8080', host: '127.0.0.1', port: 8080 },
		TargetCase{ addr: '0.0.0.0:9000', host: '127.0.0.1', port: 9000 },
		TargetCase{ addr: '192.168.1.10:8080', host: '192.168.1.10', port: 8080 },
		TargetCase{ addr: '[::1]:8080', host: '[::1]', port: 8080 },
		TargetCase{ addr: '8080', host: '127.0.0.1', port: 8080 },
		TargetCase{ addr: '', host: '127.0.0.1', port: 0 },
		TargetCase{ addr: ':junk', host: '127.0.0.1', port: 0 },
	]
	for case in cases {
		host, port := self_route_target(case.addr)
		assert host == case.host, 'host for ${case.addr}'
		assert port == case.port, 'port for ${case.addr}'
	}
}

fn test_parse_traefik_network_mode() {
	assert parse_traefik_network_mode('[{"HostConfig":{"NetworkMode":"host"}}]') == 'host'
	assert parse_traefik_network_mode('[{"HostConfig":{"NetworkMode":"bridge"}}]') == 'bridge'
	assert parse_traefik_network_mode('[{"HostConfig":{}}]') == ''
	assert parse_traefik_network_mode('[]') == ''
	assert parse_traefik_network_mode('not json') == ''
}
