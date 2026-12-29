module config

import json2
import os

const default_path = '/etc/cairn/config.json'

pub struct Config {
pub mut:
	containerd_socket        string = '/run/containerd/containerd.sock'
	nerdctl_bin              string = 'nerdctl'
	data_dir                 string = '/var/lib/cairn'
	rqlite_addr              string = 'http://127.0.0.1:4001'
	web_addr                 string = ':8080'
	auth_session_ttl_hours   int    = 168
	updater_poll_seconds     int    = 5
	self_update_poll_seconds int    = 21600
	self_update_manifest_url string
	proxy_dynamic_dir        string          = '/var/lib/cairn/traefik/dynamic'
	proxy_network            string          = 'cairn-traefik'
	traefik_config           string          = '/etc/cairn/traefik.yml'
	traefik_compose_file     string          = '/etc/cairn/compose.yaml'
	traefik_compose_env      string          = '/etc/cairn/compose.env'
	traefik_ports_override   string          = '/var/lib/cairn/traefik-ports.yaml'
	tor_image                string          = 'ghcr.io/seradedstripes/cairn-tor:latest'
	flags                    map[string]bool = map[string]bool{}
}

// load reads the config file, fills in missing flag defaults, then applies environment overrides.
// Missing flag keys are written back to the config file when it is writable.
// When the file is read-only the defaults apply in memory for that run only.
// A missing default config file is fine, but a missing file named by CAIRN_CONFIG is an error.
pub fn load() !Config {
	path := os.getenv('CAIRN_CONFIG')
	mut cfg := Config{}
	mut source_path := ''
	if path != '' {
		if !os.exists(path) {
			return error('config file not found: ${path}')
		}
		cfg = json2.decode[Config](os.read_file(path)!)!
		source_path = path
	} else if os.exists(default_path) {
		cfg = json2.decode[Config](os.read_file(default_path)!)!
		source_path = default_path
	}
	if source_path != '' {
		fill_missing_flags(mut cfg, source_path)
	}
	cfg.containerd_socket = env_or('CAIRN_CONTAINERD_SOCKET', cfg.containerd_socket)
	cfg.nerdctl_bin = env_or('CAIRN_NERDCTL', cfg.nerdctl_bin)
	cfg.data_dir = env_or('CAIRN_DATA_DIR', cfg.data_dir)
	cfg.rqlite_addr = env_or('CAIRN_RQLITE_ADDR', cfg.rqlite_addr)
	cfg.web_addr = env_or('CAIRN_WEB_ADDR', cfg.web_addr)
	cfg.auth_session_ttl_hours = env_int_or('CAIRN_AUTH_SESSION_TTL_HOURS', cfg.auth_session_ttl_hours)
	cfg.updater_poll_seconds = env_int_or('CAIRN_UPDATER_POLL_SECONDS', cfg.updater_poll_seconds)
	cfg.self_update_poll_seconds = env_int_or('CAIRN_SELF_UPDATE_POLL_SECONDS', cfg.self_update_poll_seconds)
	cfg.self_update_manifest_url = env_or('CAIRN_SELF_UPDATE_MANIFEST_URL', cfg.self_update_manifest_url)
	cfg.proxy_dynamic_dir = env_or('CAIRN_PROXY_DYNAMIC_DIR', cfg.proxy_dynamic_dir)
	cfg.proxy_network = env_or('CAIRN_PROXY_NETWORK', cfg.proxy_network)
	cfg.traefik_config = env_or('CAIRN_TRAEFIK_CONFIG', cfg.traefik_config)
	cfg.traefik_compose_file = env_or('CAIRN_COMPOSE_FILE', cfg.traefik_compose_file)
	cfg.traefik_compose_env = env_or('CAIRN_COMPOSE_ENV', cfg.traefik_compose_env)
	cfg.traefik_ports_override = env_or('CAIRN_TRAEFIK_PORTS_OVERRIDE', cfg.traefik_ports_override)
	cfg.tor_image = env_or('CAIRN_TOR_IMAGE', cfg.tor_image)
	return cfg
}

// flag_defaults returns the flag values used when a config file omits a flag.
// Explicit values in the file always win over these defaults.
fn flag_defaults() map[string]bool {
	return {
		'auth':        true
		'proxy':       true
		'tor':         true
		'self_update': false
	}
}

// fill_missing_flags adds default values for flag keys missing from the file.
// The updated config is written back when the file is writable.
// A failed write keeps the defaults in memory and logs the failure.
fn fill_missing_flags(mut cfg Config, source_path string) {
	if cfg.flags.len == 0 {
		cfg.flags = map[string]bool{}
	}
	mut dirty := false
	for flag, value in flag_defaults() {
		if flag !in cfg.flags {
			cfg.flags[flag] = value
			dirty = true
		}
	}
	if !dirty {
		return
	}
	persist_config(cfg, source_path) or {
		eprintln('cairn config: could not write updated defaults to ${source_path}: ${err}')
	}
}

// persist_config atomically replaces the config file with the encoded config.
fn persist_config(cfg Config, path string) ! {
	staged := '${path}.new-${os.getpid()}'
	defer {
		os.rm(staged) or {}
	}
	os.write_file(staged, json2.encode(cfg) + '\n')!
	os.chmod(staged, 0o600)!
	os.rename(staged, path)!
	os.chmod(path, 0o600)!
}

// enabled reports whether a feature flag is set.
pub fn (c Config) enabled(flag string) bool {
	return c.flags[flag]
}

fn env_or(name string, fallback string) string {
	value := os.getenv(name)
	if value == '' {
		return fallback
	}
	return value
}

fn env_int_or(name string, fallback int) int {
	value := os.getenv(name)
	if value == '' {
		return fallback
	}
	parsed := value.int()
	if parsed <= 0 {
		return fallback
	}
	return parsed
}
