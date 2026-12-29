module config

import os

fn test_load_applies_file_and_env() {
	path := os.join_path(os.temp_dir(), 'cairn-config-test-${os.getpid()}.json')
	os.write_file(path, '{"containerd_socket":"/tmp/from-file.sock","flags":{"proxy":true}}')!
	defer {
		os.rm(path) or {}
	}
	old_config := os.getenv('CAIRN_CONFIG')
	old_socket := os.getenv('CAIRN_CONTAINERD_SOCKET')
	defer {
		restore_env('CAIRN_CONFIG', old_config)
		restore_env('CAIRN_CONTAINERD_SOCKET', old_socket)
	}
	os.setenv('CAIRN_CONFIG', path, true)
	os.setenv('CAIRN_CONTAINERD_SOCKET', '/tmp/from-env.sock', true)
	cfg := load()!
	assert cfg.containerd_socket == '/tmp/from-env.sock'
	assert cfg.enabled('proxy')
	assert !cfg.enabled('missing')
}

fn test_load_fills_missing_flags_and_rewrites_file() {
	path := os.join_path(os.temp_dir(), 'cairn-config-fill-test-${os.getpid()}.json')
	os.write_file(path,
		'{"containerd_socket":"/tmp/from-file.sock","flags":{"auth":false,"proxy":true}}')!
	defer {
		os.rm(path) or {}
	}
	old_config := os.getenv('CAIRN_CONFIG')
	defer {
		restore_env('CAIRN_CONFIG', old_config)
	}
	os.setenv('CAIRN_CONFIG', path, true)
	cfg := load()!
	assert cfg.containerd_socket == '/tmp/from-file.sock'
	assert !cfg.enabled('auth')
	assert cfg.enabled('proxy')
	assert cfg.enabled('tor')
	assert !cfg.enabled('self_update')
	rewritten := os.read_file(path)!
	assert rewritten.contains('"tor":true')
	assert rewritten.contains('"self_update":false')
	assert rewritten.contains('"/tmp/from-file.sock"')
}

fn test_load_readonly_config_uses_defaults_in_memory() {
	dir := os.join_path(os.temp_dir(), 'cairn-config-readonly-test-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	path := os.join_path(dir, 'config.json')
	os.write_file(path, '{"flags":{"proxy":true}}')!
	defer {
		os.chmod(dir, 0o755) or {}
		os.rmdir_all(dir) or {}
	}
	old_config := os.getenv('CAIRN_CONFIG')
	defer {
		restore_env('CAIRN_CONFIG', old_config)
	}
	os.setenv('CAIRN_CONFIG', path, true)
	os.chmod(dir, 0o555)!
	cfg := load()!
	assert cfg.enabled('tor')
	assert cfg.enabled('proxy')
}

fn test_missing_explicit_config_is_error() {
	path := os.join_path(os.temp_dir(), 'cairn-config-missing-${os.getpid()}.json')
	old_config := os.getenv('CAIRN_CONFIG')
	defer {
		restore_env('CAIRN_CONFIG', old_config)
	}
	os.setenv('CAIRN_CONFIG', path, true)
	load() or {
		assert '${err}'.contains('config file not found')
		return
	}
	assert false, 'expected load to fail'
}

fn test_env_overrides_web_and_session_ttl() {
	path := os.join_path(os.temp_dir(), 'cairn-config-auth-test-${os.getpid()}.json')
	os.write_file(path, '{}')!
	old_config := os.getenv('CAIRN_CONFIG')
	old_web := os.getenv('CAIRN_WEB_ADDR')
	old_ttl := os.getenv('CAIRN_AUTH_SESSION_TTL_HOURS')
	defer {
		restore_env('CAIRN_CONFIG', old_config)
		restore_env('CAIRN_WEB_ADDR', old_web)
		restore_env('CAIRN_AUTH_SESSION_TTL_HOURS', old_ttl)
		os.rm(path) or {}
	}
	os.setenv('CAIRN_CONFIG', path, true)
	os.setenv('CAIRN_WEB_ADDR', '127.0.0.1:9090', true)
	os.setenv('CAIRN_AUTH_SESSION_TTL_HOURS', '12', true)
	cfg := load()!
	assert cfg.web_addr == '127.0.0.1:9090'
	assert cfg.auth_session_ttl_hours == 12
}

fn test_env_overrides_updater_settings() {
	path := os.join_path(os.temp_dir(), 'cairn-config-updater-test-${os.getpid()}.json')
	os.write_file(path, '{}')!
	old_config := os.getenv('CAIRN_CONFIG')
	old_poll := os.getenv('CAIRN_UPDATER_POLL_SECONDS')
	old_self_poll := os.getenv('CAIRN_SELF_UPDATE_POLL_SECONDS')
	old_manifest := os.getenv('CAIRN_SELF_UPDATE_MANIFEST_URL')
	old_proxy_dir := os.getenv('CAIRN_PROXY_DYNAMIC_DIR')
	old_proxy_network := os.getenv('CAIRN_PROXY_NETWORK')
	old_traefik_config := os.getenv('CAIRN_TRAEFIK_CONFIG')
	defer {
		restore_env('CAIRN_CONFIG', old_config)
		restore_env('CAIRN_UPDATER_POLL_SECONDS', old_poll)
		restore_env('CAIRN_SELF_UPDATE_POLL_SECONDS', old_self_poll)
		restore_env('CAIRN_SELF_UPDATE_MANIFEST_URL', old_manifest)
		restore_env('CAIRN_PROXY_DYNAMIC_DIR', old_proxy_dir)
		restore_env('CAIRN_PROXY_NETWORK', old_proxy_network)
		restore_env('CAIRN_TRAEFIK_CONFIG', old_traefik_config)
		os.rm(path) or {}
	}
	os.setenv('CAIRN_CONFIG', path, true)
	os.setenv('CAIRN_UPDATER_POLL_SECONDS', '9', true)
	os.setenv('CAIRN_SELF_UPDATE_POLL_SECONDS', '120', true)
	os.setenv('CAIRN_SELF_UPDATE_MANIFEST_URL', 'https://updates.example.test/latest.json',
		true)
	os.setenv('CAIRN_PROXY_DYNAMIC_DIR', '/tmp/traefik/dynamic', true)
	os.setenv('CAIRN_PROXY_NETWORK', 'traefik-public', true)
	os.setenv('CAIRN_TRAEFIK_CONFIG', '/tmp/cairn/traefik.yml', true)
	cfg := load()!
	assert cfg.updater_poll_seconds == 9
	assert cfg.self_update_poll_seconds == 120
	assert cfg.self_update_manifest_url == 'https://updates.example.test/latest.json'
	assert cfg.proxy_dynamic_dir == '/tmp/traefik/dynamic'
	assert cfg.proxy_network == 'traefik-public'
	assert cfg.traefik_config == '/tmp/cairn/traefik.yml'
	assert cfg.traefik_ports_override == '/var/lib/cairn/traefik-ports.yaml'
}

fn restore_env(name string, value string) {
	if value == '' {
		os.unsetenv(name)
	} else {
		os.setenv(name, value, true)
	}
}
