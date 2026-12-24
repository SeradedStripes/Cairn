module updater

import containerd

fn test_counter_delta_handles_new_and_reset_counters() {
	mut previous := map[string]NetworkCounters{}
	mut rx, tx := counter_delta(mut previous, 'ctr:a', 100, 50)
	assert rx == 0 && tx == 0
	rx, tx = counter_delta(mut previous, 'ctr:a', 250, 130)
	assert rx == 150 && tx == 80
	rx, tx = counter_delta(mut previous, 'ctr:a', 30, 10)
	assert rx == 0 && tx == 0
	rx, tx = counter_delta(mut previous, 'ctr:a', 45, 18)
	assert rx == 15 && tx == 8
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
		drx, dtx := counter_delta(mut previous, 'ctr:${container.name}', container.rx_bytes, container.tx_bytes)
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
