module main

import auth
import config
import containerd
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
	println('database ready')
	if cfg.enabled('auth') {
		auth_service := auth.new(database, cfg.auth_session_ttl_hours)
		web.run(cfg.web_addr, auth_service)
		return
	}
	client := containerd.new(cfg.nerdctl_bin, cfg.containerd_socket)
	println(client.version()!)
	containers := client.containers()!
	if containers.len == 0 {
		println('no running containers')
		return
	}
	println('ID\tNAME\tIMAGE\tSTATUS')
	for container in containers {
		println('${container.id}\t${container.name}\t${container.image}\t${container.status}')
	}
}
