module updater

import db
import os
import proxy
import shell

pub struct TraefikSyncConfig {
pub:
	enabled        bool
	static_path    string
	ports_override string
	compose_file   string
	compose_env    string
	nerdctl_bin    string
	socket         string
}

// sync_traefik_entrypoints applies entrypoint changes and recreates Traefik only when needed.
pub fn sync_traefik_entrypoints(cfg TraefikSyncConfig, services []db.Service) !bool {
	if !cfg.enabled || cfg.static_path == '' {
		return false
	}
	result := proxy.sync_entrypoints(cfg.static_path, cfg.ports_override, services)!
	if !result.recreate {
		return result.changed
	}
	recreated := shell.run(.nerdctl_traefik_recreate, [
		cfg.nerdctl_bin,
		cfg.socket,
		cfg.compose_file,
		cfg.ports_override,
		cfg.compose_env,
	]) or {
		os.rm(cfg.ports_override) or {}
		return err
	}
	if recreated.exit_code != 0 {
		os.rm(cfg.ports_override) or {}
		return error('nerdctl Traefik recreate failed: ${recreated.stderr.trim_space()}')
	}
	return true
}
