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
// Decreasing counters are treated as resets and rebaselined without traffic.
pub fn run_network_collector(store &db.Client, nerdctl containerd.Client, poll_seconds int) {
	mut interval := time.second * poll_seconds
	if interval < network_collector_interval {
		interval = network_collector_interval
	}
	mut previous := load_network_baselines(store)
	mut resource_state := ResourceCollectorState{
		previous_cpu: map[string]u64{}
	}
	mut last_disk := i64(0)
	mut last_error := ''
	mut last_rollup := i64(0)
	for {
		mut attr_failed := false
		apps, svc_by_uid, services_by_app, app_uids := attribution_maps(store) or {
			attr_failed = true
			message := normalize_sync_error('${err}')
			if message != last_error {
				eprintln('cairn collector: ${message}')
				last_error = message
			}
			[]db.AppSummary{}, map[string]db.Service{}, map[string][]db.Service{}, map[string]bool{}
		}
		now := time.now().unix()
		if !attr_failed {
			collect_network_once(store, nerdctl, mut previous, apps, svc_by_uid, services_by_app,
				app_uids) or {
				message := normalize_sync_error('${err}')
				if message != last_error {
					eprintln('cairn network collector: ${message}')
					last_error = message
				}
			}
			collect_resource_once(store, nerdctl, mut resource_state, apps, svc_by_uid,
				services_by_app, app_uids) or {
				message := normalize_sync_error('resource: ${err}')
				if message != last_error {
					eprintln('cairn resource collector: ${message}')
					last_error = message
				}
			}
			if now - last_disk >= disk_sample_interval_seconds {
				last_disk = now
				collect_disk_once(store, nerdctl, apps, svc_by_uid, services_by_app, app_uids) or {
					message := normalize_sync_error('disk: ${err}')
					if message != last_error {
						eprintln('cairn disk collector: ${message}')
						last_error = message
					}
				}
			}
		}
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

fn collect_network_once(store &db.Client, nerdctl containerd.Client, mut previous map[string]NetworkCounters, apps []db.AppSummary, svc_by_uid map[string]db.Service, services_by_app map[string][]db.Service, app_uids map[string]bool) ! {
	mut rx_by_scope := map[string]u64{}
	mut tx_by_scope := map[string]u64{}
	rx_by_scope['system'] = u64(0)
	tx_by_scope['system'] = u64(0)
	rx_by_scope['unmanaged'] = u64(0)
	tx_by_scope['unmanaged'] = u64(0)
	rx_by_scope['cairn'] = u64(0)
	tx_by_scope['cairn'] = u64(0)
	for app in apps {
		rx_by_scope[app.uid] = u64(0)
		tx_by_scope[app.uid] = u64(0)
		for service in services_by_app[app.uid] or { []db.Service{} } {
			rx_by_scope['svc:${service.uid}'] = u64(0)
			tx_by_scope['svc:${service.uid}'] = u64(0)
		}
	}
	mut pending := map[string]NetworkCounters{}
	for container in nerdctl.container_network_counters()! {
		name := container.name.trim_left('/')
		// Host-shared containers all expose the host NIC counters.
		// Their traffic is already recorded at system scope.
		if container.hostshared {
			continue
		}
		drx, dtx := counter_delta(previous, mut pending, 'ctr:${name}', container.rx_bytes,
			container.tx_bytes)
		if name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			rx_by_scope['cairn'] = (rx_by_scope['cairn'] or { u64(0) }) + drx
			tx_by_scope['cairn'] = (tx_by_scope['cairn'] or { u64(0) }) + dtx
			ctr_key := 'ctr:${name}'
			rx_by_scope[ctr_key] = (rx_by_scope[ctr_key] or { u64(0) }) + drx
			tx_by_scope[ctr_key] = (tx_by_scope[ctr_key] or { u64(0) }) + dtx
			continue
		}
		app_uid, svc_uid, _ := db.attribute_service(name, svc_by_uid, services_by_app, app_uids)
		key := if app_uid == '' { 'unmanaged' } else { app_uid }
		rx_by_scope[key] = (rx_by_scope[key] or { u64(0) }) + drx
		tx_by_scope[key] = (tx_by_scope[key] or { u64(0) }) + dtx
		if svc_uid != '' {
			svc_key := 'svc:${svc_uid}'
			rx_by_scope[svc_key] = (rx_by_scope[svc_key] or { u64(0) }) + drx
			tx_by_scope[svc_key] = (tx_by_scope[svc_key] or { u64(0) }) + dtx
		} else if app_uid == '' {
			ctr_key := 'ctr:${name}'
			rx_by_scope[ctr_key] = (rx_by_scope[ctr_key] or { u64(0) }) + drx
			tx_by_scope[ctr_key] = (tx_by_scope[ctr_key] or { u64(0) }) + dtx
		}
	}
	for iface in nerdctl.system_interface_counters()! {
		drx, dtx := counter_delta(previous, mut pending, 'sys:${iface.name}', iface.rx_bytes,
			iface.tx_bytes)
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
	// Commit baselines only after the samples are stored.
	// A failed record must not discard this interval's traffic.
	for key, counters in pending {
		previous[key] = counters
	}
	store.set_setting('network_counter_baselines', serialize_network_baselines(previous))!
}

// counter_delta computes an interval delta and stages the new baseline in pending.
// Decreasing counters are treated as resets and rebaselined without traffic.
fn counter_delta(previous map[string]NetworkCounters, mut pending map[string]NetworkCounters, key string, rx u64, tx u64) (u64, u64) {
	pending[key] = NetworkCounters{ rx: rx, tx: tx }
	old := previous[key] or {
		return u64(0), u64(0)
	}
	drx := if rx >= old.rx { rx - old.rx } else { u64(0) }
	dtx := if tx >= old.tx { tx - old.tx } else { u64(0) }
	return drx, dtx
}

const baselines_setting_key = 'network_counter_baselines'

// load_network_baselines reads persisted counter baselines from the store.
// Missing or malformed values yield an empty baseline set.
fn load_network_baselines(store &db.Client) map[string]NetworkCounters {
	return parse_network_baselines(store.get_setting(baselines_setting_key) or { '' })
}

// serialize_network_baselines renders baselines as sorted key rx tx lines.
fn serialize_network_baselines(baselines map[string]NetworkCounters) string {
	mut keys := baselines.keys()
	keys.sort()
	mut lines := []string{cap: keys.len}
	for key in keys {
		counters := baselines[key]
		lines << '${key} ${counters.rx} ${counters.tx}'
	}
	return lines.join('\n')
}

// parse_network_baselines parses serialized baselines, skipping malformed lines.
fn parse_network_baselines(content string) map[string]NetworkCounters {
	mut baselines := map[string]NetworkCounters{}
	for line in content.split_into_lines() {
		fields := line.trim_space().split(' ').filter(it != '')
		if fields.len != 3 {
			continue
		}
		rx := fields[1].u64()
		tx := fields[2].u64()
		if fields[1] != rx.str() || fields[2] != tx.str() {
			continue
		}
		baselines[fields[0]] = NetworkCounters{ rx: rx, tx: tx }
	}
	return baselines
}

fn rollup_network(store &db.Client, now i64) ! {
	store.rollup_network_samples(now - network_raw_retention_seconds, i64(3600), 'raw', 'hour')!
	store.rollup_network_samples(now - network_hourly_retention_seconds, i64(86400), 'hour', 'day')!
	rollup_history(store, now)!
}
