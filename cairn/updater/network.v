module updater

import containerd
import db
import time

const network_collector_interval = 15 * time.second
const network_raw_retention_seconds = i64(35 * 86400)
const network_hourly_retention_seconds = i64(400 * 86400)
const network_rollup_interval_seconds = i64(3600)

struct NetworkCounters {
	rx u64
	tx u64
}

// run_network_collector records per-scope network deltas on an interval.
// Containers first seen in an interval only set their baseline.
// Counter resets after a restart count the current value as new traffic.
pub fn run_network_collector(store &db.Client, nerdctl containerd.Client, poll_seconds int) {
	mut interval := time.second * poll_seconds
	if interval < network_collector_interval {
		interval = network_collector_interval
	}
	mut previous := map[string]NetworkCounters{}
	mut last_error := ''
	mut last_rollup := i64(0)
	for {
		collect_network_once(store, nerdctl, mut previous) or {
			message := normalize_sync_error('${err}')
			if message != last_error {
				eprintln('cairn network collector: ${message}')
				last_error = message
			}
		}
		now := time.now().unix()
		if now - last_rollup >= network_rollup_interval_seconds {
			rollup_network(store, now) or {
				message := normalize_sync_error('${err}')
				if message != last_error {
					eprintln('cairn network collector: ${message}')
					last_error = message
				}
			}
			last_rollup = now
		}
		time.sleep(interval)
	}
}

fn collect_network_once(store &db.Client, nerdctl containerd.Client, mut previous map[string]NetworkCounters) ! {
	apps := store.app_summaries()!
	mut svc_app := map[string]string{}
	mut app_uids := map[string]bool{}
	for app in apps {
		app_uids[app.uid] = true
		for service in store.services(app.uid)! {
			svc_app[service.uid] = app.uid
		}
	}
	mut rx_by_scope := map[string]u64{}
	mut tx_by_scope := map[string]u64{}
	rx_by_scope['system'] = u64(0)
	tx_by_scope['system'] = u64(0)
	rx_by_scope['unmanaged'] = u64(0)
	tx_by_scope['unmanaged'] = u64(0)
	for app in apps {
		rx_by_scope[app.uid] = u64(0)
		tx_by_scope[app.uid] = u64(0)
	}
	for container in nerdctl.container_network_counters()! {
		name := container.name.trim_left('/')
		if name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			continue
		}
		drx, dtx := counter_delta(mut previous, 'ctr:${name}', container.rx_bytes, container.tx_bytes)
		scope := db.attribute_container(name, svc_app, app_uids)
		key := if scope == '' { 'unmanaged' } else { scope }
		rx_by_scope[key] = (rx_by_scope[key] or { u64(0) }) + drx
		tx_by_scope[key] = (tx_by_scope[key] or { u64(0) }) + dtx
	}
	for iface in nerdctl.system_interface_counters()! {
		drx, dtx := counter_delta(mut previous, 'sys:${iface.name}', iface.rx_bytes, iface.tx_bytes)
		rx_by_scope['system'] = (rx_by_scope['system'] or { u64(0) }) + drx
		tx_by_scope['system'] = (tx_by_scope['system'] or { u64(0) }) + dtx
	}
	ts := time.now().unix()
	mut samples := []db.NetworkSample{cap: rx_by_scope.len}
	for scope, rx in rx_by_scope {
		samples << db.NetworkSample{
			scope:      scope
			ts:         ts
			rx_delta:   rx
			tx_delta:   tx_by_scope[scope] or { u64(0) }
			resolution: 'raw'
		}
	}
	store.record_network_samples(samples)!
}

fn counter_delta(mut previous map[string]NetworkCounters, key string, rx u64, tx u64) (u64, u64) {
	old := previous[key] or {
		previous[key] = NetworkCounters{ rx: rx, tx: tx }
		return u64(0), u64(0)
	}
	previous[key] = NetworkCounters{ rx: rx, tx: tx }
	drx := if rx >= old.rx { rx - old.rx } else { rx }
	dtx := if tx >= old.tx { tx - old.tx } else { tx }
	return drx, dtx
}

fn rollup_network(store &db.Client, now i64) ! {
	store.rollup_network_samples(now - network_raw_retention_seconds, i64(3600), 'raw', 'hour')!
	store.rollup_network_samples(now - network_hourly_retention_seconds, i64(86400), 'hour', 'day')!
}
