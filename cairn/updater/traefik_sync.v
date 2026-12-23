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
	dynamic_dir    string
	web_addr       string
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
			sync_cairn_self_route(store, cfg, email) or {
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

// sync_cairn_self_route exposes Cairn itself through Traefik from stored settings.
// The direct Cairn address stays available regardless, since this only adds a route.
fn sync_cairn_self_route(store &db.Client, cfg TraefikSyncConfig, email string) ! {
	if cfg.dynamic_dir == '' {
		return
	}
	mut manager := proxy.new(cfg.dynamic_dir, '', true)
	manager.acme_enabled = email.trim_space() != ''
	enabled := (store.get_setting('cairn_traefik_enabled') or { '' }) == '1'
	host := store.get_setting('cairn_traefik_url') or { '' }
	https := (store.get_setting('cairn_traefik_https') or { '' }) == '1'
	apply_self_route(mut manager, enabled, host, https, cfg.web_addr)!
}

// apply_self_route publishes or removes the cairn-self Traefik route.
// Traefik forwards to Cairn's own listen address on the host network.
fn apply_self_route(mut manager proxy.Manager, enabled bool, host string, https bool, web_addr string) ! {
	target_host, target_port := self_route_target(web_addr)
	if !enabled || host.trim_space() == '' || target_port <= 0 {
		manager.unpublish('self')!
		return
	}
	manager.publish(proxy.ServiceRoutes{
		uid:       'self'
		http_host: host.trim_space()
		http_port: target_port
		https:     https
	}, target_host)!
}

// self_route_target turns a listen address into a dialable host and port.
// Wildcard binds become loopback, since Traefik shares the host network.
fn self_route_target(web_addr string) (string, int) {
	trimmed := web_addr.trim_space()
	if trimmed == '' {
		return '127.0.0.1', 0
	}
	if !trimmed.contains(':') {
		port := trimmed.int()
		if port.str() != trimmed {
			return '127.0.0.1', 0
		}
		return '127.0.0.1', port
	}
	port_text := trimmed.all_after_last(':')
	port := port_text.int()
	if port_text != port.str() {
		return '127.0.0.1', 0
	}
	host := trimmed.all_before_last(':').trim_space()
	if host == '' || host == '0.0.0.0' || host == '::' || host == '[::]' {
		return '127.0.0.1', port
	}
	unbracketed := host.trim('[]')
	if unbracketed.contains(':') {
		return '[' + unbracketed + ']', port
	}
	return unbracketed, port
}
