module updater

import db
import os
import proxy
import shell
import time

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
pub fn sync_traefik_entrypoints(cfg TraefikSyncConfig, services []db.Service, email string, custom []db.TraefikEntrypoint) !bool {
	if !cfg.enabled || cfg.static_path == '' {
		return false
	}
	result := proxy.sync_entrypoints(cfg.static_path, cfg.ports_override, services, email, custom)!
	if !result.recreate {
		return result.changed
	}
	recreate_traefik(cfg)!
	return true
}

// recreate_traefik recreates the Traefik container from the saved Compose files.
pub fn recreate_traefik(cfg TraefikSyncConfig) ! {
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
	eprintln('cairn traefik sync: recreated Traefik (blue/green)')
}

const traefik_sync_interval = 5 * time.second

// run_traefik_sync reconciles Traefik entrypoints with the stored service routing.
// It syncs once immediately and then rechecks on the sync interval.
// Failures are logged once per distinct error and retried on the next pass.
pub fn run_traefik_sync(store &db.Client, cfg TraefikSyncConfig, poll_seconds int) {
	if !cfg.enabled {
		return
	}
	mut interval := time.second * poll_seconds
	if interval < traefik_sync_interval {
		interval = traefik_sync_interval
	}
	mut last_error := ''
	for {
		mut list_failed := false
		services := store.all_services() or {
			list_failed = true
			message := 'Traefik entrypoint sync could not list services: ${err}'
			if message != last_error {
				eprintln('cairn traefik sync: ${message}')
				last_error = message
			}
			[]db.Service{}
		}
		if !list_failed {
			mut sync_failed := false
			email := store.get_setting('letsencrypt_email') or { '' }
			custom := store.traefik_entrypoints() or { []db.TraefikEntrypoint{} }
			sync_traefik_entrypoints(cfg, services, email, custom) or {
				sync_failed = true
				message := normalize_sync_error('${err}')
				if message != last_error {
					eprintln('cairn traefik sync: ${message}')
					last_error = message
				}
			}
			if !sync_failed {
				last_error = ''
			}
		}
		time.sleep(interval)
	}
}

// normalize_sync_error strips volatile log prefixes so retries dedupe correctly.
fn normalize_sync_error(message string) string {
	idx := message.index('msg=') or { -1 }
	if idx >= 0 {
		return message[idx + 4..].trim_space()
	}
	return message
}
