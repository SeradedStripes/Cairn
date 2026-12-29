module main

import auth
import config
import db
import containerd
import dev
import os
import proxy
import updater
import web

fn main() {
	run() or {
		eprintln('cairn: ${err}')
		exit(1)
	}
}

fn sync_registry_auth(store &db.Client, data_dir string) {
	username := store.get_setting('github_registry_username') or { '' }
	token := store.get_setting('github_registry_token') or { '' }
	if username == '' || token == '' {
		containerd.clear_registry_auth(data_dir)
		return
	}
	containerd.save_registry_auth(data_dir, containerd.RegistryAuth{
		username: username
		token:    token
	}) or { eprintln('cairn: registry auth could not be synced: ${err}') }
}

fn run() ! {
	cfg := config.load()!
	if os.getenv('CAIRN_DEV_UI') == '1' {
		run_dev_ui(cfg)
		return
	}
	database := db.new(cfg.rqlite_addr)
	database.init()!
	mut proxy_manager := proxy.new(cfg.proxy_dynamic_dir, cfg.proxy_network, cfg.enabled('proxy'))
	proxy_manager.data_dir = cfg.data_dir
	proxy_enabled := cfg.enabled('proxy')
	traefik_sync := updater.TraefikSyncConfig{
		enabled:        proxy_enabled
		static_path:    cfg.traefik_config
		ports_override: cfg.traefik_ports_override
		compose_file:   cfg.traefik_compose_file
		compose_env:    cfg.traefik_compose_env
		nerdctl_bin:    cfg.nerdctl_bin
		socket:         cfg.containerd_socket
		dynamic_dir:    cfg.proxy_dynamic_dir
		web_addr:       cfg.web_addr
	}
	nerdctl := containerd.new(cfg.nerdctl_bin, cfg.containerd_socket, cfg.data_dir, proxy_enabled,
		cfg.proxy_dynamic_dir, cfg.proxy_network)
	sync_registry_auth(&database, cfg.data_dir)
	updater.reconcile_desired_state(&database, nerdctl) or {
		eprintln('cairn reconcile: ${err}')
	}
	tor_sync := updater.TorSyncConfig{
		enabled:       cfg.enabled('tor')
		nerdctl_bin:   cfg.nerdctl_bin
		socket:        cfg.containerd_socket
		data_dir:      cfg.data_dir
		image:         cfg.tor_image
		proxy_network: cfg.proxy_network
	}
	go updater.run_app_with_transformer(&database, nerdctl, proxy_manager, cfg.updater_poll_seconds)
	go updater.run_traefik_sync(&database, traefik_sync, cfg.updater_poll_seconds)
	go updater.run_tor_sync(&database, nerdctl, tor_sync, cfg.updater_poll_seconds)
	go updater.run_network_collector(&database, nerdctl, cfg.updater_poll_seconds)
	if cfg.enabled('self_update') && cfg.self_update_manifest_url != '' {
		go updater.run_self(cfg.self_update_manifest_url, cfg.self_update_poll_seconds)
	}
	auth_service := auth.new(database, cfg.auth_session_ttl_hours)
	update_manager := updater.new_server_update_manager(cfg.nerdctl_bin, cfg.containerd_socket,
		cfg.data_dir, cfg.web_addr.all_after_last(':'))
	web.run_with_runtime(cfg.web_addr, auth_service, database, cfg.enabled('auth'),
		update_manager, traefik_sync, fn [nerdctl] () ![]containerd.Container {
			return nerdctl.containers()
		}, true, fn [nerdctl] () ![]containerd.ContainerStats {
			return nerdctl.container_stats()
		}, true, fn [nerdctl] () !containerd.CgroupUsage {
			return nerdctl.cgroup_usage()
		}, true, fn [nerdctl] () !containerd.DiskUsage {
			return nerdctl.disk_usage()
		}, true)
}

fn run_dev_ui(cfg config.Config) {
	mut store := dev.new_store()
	auth_service := auth.new(store, cfg.auth_session_ttl_hours)
	update_manager := updater.new_server_update_manager(cfg.nerdctl_bin, cfg.containerd_socket,
		cfg.data_dir, cfg.web_addr.all_after_last(':'))
	traefik_sync := updater.TraefikSyncConfig{}
	web.run_with_runtime(cfg.web_addr, auth_service, store, false, update_manager, traefik_sync,
		fn () ![]containerd.Container {
			return []containerd.Container{}
		}, false, fn () ![]containerd.ContainerStats {
			return []containerd.ContainerStats{}
		}, false, fn () !containerd.CgroupUsage {
			return containerd.CgroupUsage{}
		}, false, fn () !containerd.DiskUsage {
			return containerd.DiskUsage{}
		}, false)
}
