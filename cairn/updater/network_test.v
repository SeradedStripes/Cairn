module updater

import containerd

fn test_counter_delta_handles_new_and_reset_counters() {
	mut previous := map[string]NetworkCounters{}
	mut pending := map[string]NetworkCounters{}
	mut rx, tx := counter_delta(previous, mut pending, 'ctr:a', 100, 50)
	assert rx == 0 && tx == 0
	// Baselines stay untouched until the caller commits pending values.
	assert previous.len == 0
	commit_pending(mut previous, pending)
	pending = map[string]NetworkCounters{}
	rx, tx = counter_delta(previous, mut pending, 'ctr:a', 250, 130)
	assert rx == 150 && tx == 80
	commit_pending(mut previous, pending)
	pending = map[string]NetworkCounters{}
	rx, tx = counter_delta(previous, mut pending, 'ctr:a', 30, 10)
	assert rx == 0 && tx == 0
	commit_pending(mut previous, pending)
	pending = map[string]NetworkCounters{}
	rx, tx = counter_delta(previous, mut pending, 'ctr:a', 45, 18)
	assert rx == 15 && tx == 8
}

fn commit_pending(mut previous map[string]NetworkCounters, pending map[string]NetworkCounters) {
	for key, counters in pending {
		previous[key] = counters
	}
}

fn test_network_baselines_round_trip() {
	baselines := {
		'ctr:cairn-app1-web-1': NetworkCounters{ rx: 1000, tx: 2000 }
		'sys:eth0':             NetworkCounters{ rx: 9999999999, tx: 42 }
	}
	serialized := serialize_network_baselines(baselines)
	assert serialized == 'ctr:cairn-app1-web-1 1000 2000\nsys:eth0 9999999999 42'
	parsed := parse_network_baselines(serialized)
	assert parsed.len == 2
	assert parsed['ctr:cairn-app1-web-1']!.rx == 1000
	assert parsed['ctr:cairn-app1-web-1']!.tx == 2000
	assert parsed['sys:eth0']!.rx == 9999999999
	assert parse_network_baselines('').len == 0
	assert parse_network_baselines('garbage line\nctr:x notanumber 5\nctr:y 7').len == 0
}

fn test_cpu_milli_between_scales_and_clamps() {
	// Half a core over the interval is 50,000 milli-percent (50%).
	assert cpu_milli_between(1000000, 1500000, 1000000.0) == 50000
	assert cpu_milli_between(0, 1000000, 1000000.0) == 100000
	assert cpu_milli_between(500000, 100000, 1000000.0) == 0
	assert cpu_milli_between(0, 1000000, 0.0) == 0
}

fn test_hostshared_containers_do_not_emit_per_container_deltas() {
	mut previous := map[string]NetworkCounters{}
	previous['ctr:cairn'] = NetworkCounters{ rx: 1000, tx: 2000 }
	previous['ctr:cairn-traefik'] = NetworkCounters{ rx: 1000, tx: 2000 }
	previous['ctr:svc'] = NetworkCounters{ rx: 100, tx: 50 }

	mut rx_by_scope := map[string]u64{}
	mut tx_by_scope := map[string]u64{}
	rx_by_scope['cairn'] = u64(0)
	tx_by_scope['cairn'] = u64(0)
	for container in [
		containerd.ContainerNetwork{ name: 'cairn', rx_bytes: 5000, tx_bytes: 9000, hostshared: true },
		containerd.ContainerNetwork{ name: 'cairn-traefik', rx_bytes: 5000, tx_bytes: 9000, hostshared: true },
		containerd.ContainerNetwork{ name: 'svc', rx_bytes: 250, tx_bytes: 130 },
	] {
		if container.hostshared {
			continue
		}
		mut pending := map[string]NetworkCounters{}
		drx, dtx := counter_delta(previous, mut pending, 'ctr:${container.name}',
			container.rx_bytes, container.tx_bytes)
		if container.name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			rx_by_scope['cairn'] = (rx_by_scope['cairn'] or { u64(0) }) + drx
			tx_by_scope['cairn'] = (tx_by_scope['cairn'] or { u64(0) }) + dtx
			continue
		}
		rx_by_scope[container.name] = drx
		tx_by_scope[container.name] = dtx
	}
	assert rx_by_scope['cairn'] == 0 && tx_by_scope['cairn'] == 0
	assert rx_by_scope['svc'] == 150 && tx_by_scope['svc'] == 80
	assert previous['ctr:cairn']!.rx == 1000
}

fn test_add_resource_total_keeps_cpu_and_memory_independent() {
	mut totals := map[string]ResourceTotals{}
	add_resource_total(mut totals, 'svc:1', 25000, true, 0, false)
	add_resource_total(mut totals, 'svc:1', 0, false, 536870912, true)
	assert totals['svc:1']!.cpu_milli == 25000
	assert totals['svc:1']!.cpu_known
	assert totals['svc:1']!.mem == 536870912
	assert totals['svc:1']!.mem_known
}
