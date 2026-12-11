module main

import config
import containerd
import db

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
