module main

import auth
import config
import db
import containerd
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
	nerdctl := containerd.new(cfg.nerdctl_bin, cfg.containerd_socket, cfg.data_dir)
	go updater.run_app(&database, nerdctl, cfg.updater_poll_seconds)
	if cfg.enabled('self_update') && cfg.self_update_manifest_url != '' {
		go updater.run_self(cfg.self_update_manifest_url, cfg.self_update_poll_seconds)
	}
	auth_service := auth.new(database, cfg.auth_session_ttl_hours)
	web.run(cfg.web_addr, auth_service, database, cfg.enabled('auth'))
}
