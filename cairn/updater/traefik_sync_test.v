module updater

import db
import os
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
