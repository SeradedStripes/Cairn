module main

import auth
import config
import db
import containerd
import proxy
import updater
import web

fn main() {
	run() or {
		eprintln('cairn: ${err}')
		exit(1)
	}
}

fn run() ! {
	cfg := config.load()!
	database := db.new(cfg.rqlite_addr)
	database.init()!
	proxy_manager := proxy.new(cfg.proxy_dynamic_dir, cfg.proxy_network)
	proxy_enabled := cfg.enabled('proxy')
	nerdctl := containerd.new(cfg.nerdctl_bin, cfg.containerd_socket, cfg.data_dir, proxy_enabled,
		cfg.proxy_dynamic_dir, cfg.proxy_network)
	if proxy_enabled {
		go updater.run_app_with_transformer(&database, nerdctl, proxy_manager, cfg.updater_poll_seconds)
	} else {
		go updater.run_app(&database, nerdctl, cfg.updater_poll_seconds)
	}
	if cfg.enabled('self_update') && cfg.self_update_manifest_url != '' {
		go updater.run_self(cfg.self_update_manifest_url, cfg.self_update_poll_seconds)
	}
	auth_service := auth.new(database, cfg.auth_session_ttl_hours)
	update_manager := updater.new_server_update_manager(cfg.nerdctl_bin, cfg.containerd_socket,
		cfg.data_dir, cfg.web_addr.all_after_last(':'))
	web.run_with_update_manager(cfg.web_addr, auth_service, database, cfg.enabled('auth'),
		update_manager)
}
