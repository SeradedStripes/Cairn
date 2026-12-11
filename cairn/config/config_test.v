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

fn restore_env(name string, value string) {
	if value == '' {
		os.unsetenv(name)
	} else {
		os.setenv(name, value, true)
	}
}
