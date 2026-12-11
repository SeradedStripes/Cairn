module main

import auth
import config
import db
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
	auth_service := auth.new(database, cfg.auth_session_ttl_hours)
	web.run(cfg.web_addr, auth_service, database, cfg.enabled('auth'))
}
