module updater

import containerd
import db
import time

const disk_sample_interval_seconds = i64(900)

struct ResourceTotals {
mut:
	cpu_milli i64
	cpu_known bool
	mem       u64
	mem_known bool
}

struct DiskTotals {
mut:
	rootfs   u64
	writable u64
	mounts   u64
}

struct ResourceCollectorState {
mut:
	previous_cpu map[string]u64
	previous_ts  i64
}

// cpu_milli_between converts a usage_usec delta to milli-percent (100000 = one core).
fn cpu_milli_between(previous u64, current u64, elapsed_us f64) i64 {
	if current <= previous || elapsed_us <= 0 {
		return i64(0)
	}
	return i64(f64(current - previous) / elapsed_us * 100000.0)
}

fn attribution_maps(store &db.Client) !([]db.AppSummary, map[string]db.Service, map[string][]db.Service, map[string]bool) {
	apps := store.app_summaries()!
	mut app_uids := map[string]bool{}
	for app in apps {
		app_uids[app.uid] = true
	}
	mut svc_by_uid := map[string]db.Service{}
	mut services_by_app := map[string][]db.Service{}
	for service in store.all_services()! {
		services_by_app[service.app_uid] << service
		svc_by_uid[service.uid] = service
	}
	return apps, svc_by_uid, services_by_app, app_uids
}

// collect_resource_once records per-scope CPU/memory gauges from raw counters.
// The first tick only sets CPU baselines, mirroring the network collector.
fn collect_resource_once(store &db.Client, nerdctl containerd.Client, mut state ResourceCollectorState, apps []db.AppSummary, svc_by_uid map[string]db.Service, services_by_app map[string][]db.Service, app_uids map[string]bool) ! {
	counters := nerdctl.resource_counters()!
	mut previous_cpu := state.previous_cpu
	mut previous_ts := state.previous_ts
	now := time.now().unix()
	if previous_ts <= 0 {
		for container in counters.containers {
			if container.cpu_known {
				previous_cpu['ctr:${container.name}'] = container.cpu_usage_usec
			}
		}
		if counters.root_cpu_known {
			previous_cpu['root'] = counters.root_cpu_usec
		}
		previous_ts = now
		state.previous_cpu = previous_cpu
		state.previous_ts = previous_ts
		return
	}
	elapsed_us := f64(now - previous_ts) * 1000000.0
	if elapsed_us <= 0 {
		return
	}
	mut totals_by_scope := map[string]ResourceTotals{}
	for app in apps {
		totals_by_scope[app.uid] = ResourceTotals{}
		for service in services_by_app[app.uid] or { []db.Service{} } {
			totals_by_scope['svc:${service.uid}'] = ResourceTotals{}
		}
	}
	totals_by_scope['cairn'] = ResourceTotals{}
	totals_by_scope['unmanaged'] = ResourceTotals{}
	mut container_cpu_milli := i64(0)
	mut container_mem := u64(0)
	mut seen := map[string]bool{}
	for container in counters.containers {
		name := container.name.trim_left('/')
		key := 'ctr:${name}'
		seen[key] = true
		mut cpu_milli := i64(0)
		mut cpu_counted := false
		if container.cpu_known {
			previous := previous_cpu[key] or { container.cpu_usage_usec }
			if key in previous_cpu {
				cpu_milli = cpu_milli_between(previous, container.cpu_usage_usec, elapsed_us)
			}
			previous_cpu[key] = container.cpu_usage_usec
			cpu_counted = true
		} else if container.cpu_rate_known {
			cpu_milli = container.cpu_rate_milli
			cpu_counted = true
		}
		mem := if container.mem_known { container.mem_working_set } else { u64(0) }
		if cpu_counted {
			container_cpu_milli += cpu_milli
		}
		if container.mem_known {
			container_mem += mem
		}
		if name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			add_resource_total(mut totals_by_scope, 'cairn', cpu_milli, cpu_counted, mem,
				container.mem_known)
			add_resource_total(mut totals_by_scope, key, cpu_milli, cpu_counted, mem,
				container.mem_known)
			continue
		}
		app_uid, svc_uid, _ := db.attribute_service(name, svc_by_uid, services_by_app, app_uids)
		if app_uid == '' {
			add_resource_total(mut totals_by_scope, 'unmanaged', cpu_milli, cpu_counted,
				mem, container.mem_known)
			add_resource_total(mut totals_by_scope, key, cpu_milli, cpu_counted, mem,
				container.mem_known)
		} else {
			add_resource_total(mut totals_by_scope, app_uid, cpu_milli, cpu_counted, mem,
				container.mem_known)
			if svc_uid != '' {
				add_resource_total(mut totals_by_scope, 'svc:${svc_uid}', cpu_milli,
					cpu_counted, mem, container.mem_known)
			}
		}
	}
	for key in previous_cpu.keys() {
		if key != 'root' && !seen[key] {
			previous_cpu.delete(key)
		}
	}
	if counters.root_cpu_known || counters.root_mem_known {
		mut system := ResourceTotals{}
		if counters.root_cpu_known {
			previous_root := previous_cpu['root'] or { counters.root_cpu_usec }
			if previous_root != counters.root_cpu_usec || 'root' in previous_cpu {
				root_cpu_milli := cpu_milli_between(previous_root, counters.root_cpu_usec, elapsed_us)
				system.cpu_milli = if root_cpu_milli > container_cpu_milli {
					root_cpu_milli - container_cpu_milli
				} else {
					i64(0)
				}
				system.cpu_known = true
			}
		}
		if counters.root_mem_known {
			system.mem = if counters.root_mem > container_mem {
				counters.root_mem - container_mem
			} else {
				u64(0)
			}
			system.mem_known = true
		}
		totals_by_scope['system'] = system
	}
	if counters.root_cpu_known {
		previous_cpu['root'] = counters.root_cpu_usec
	}
	previous_ts = now
	state.previous_cpu = previous_cpu
	state.previous_ts = previous_ts
	mut samples := []db.ResourceSample{cap: totals_by_scope.len}
	for scope, total in totals_by_scope {
		samples << db.ResourceSample{
			scope:      scope
			ts:         now
			cpu_milli:  total.cpu_milli
			mem_bytes:  total.mem
			resolution: 'raw'
		}
	}
	store.record_resource_samples(samples)!
}

// collect_disk_once records per-scope disk gauges from a full measurement pass.
fn collect_disk_once(store &db.Client, nerdctl containerd.Client, apps []db.AppSummary, svc_by_uid map[string]db.Service, services_by_app map[string][]db.Service, app_uids map[string]bool) ! {
	usage := nerdctl.disk_usage()!
	if !usage.available {
		return
	}
	mut totals_by_scope := map[string]DiskTotals{}
	for app in apps {
		totals_by_scope[app.uid] = DiskTotals{}
		for service in services_by_app[app.uid] or { []db.Service{} } {
			totals_by_scope['svc:${service.uid}'] = DiskTotals{}
		}
	}
	totals_by_scope['cairn'] = DiskTotals{}
	totals_by_scope['unmanaged'] = DiskTotals{}
	for container in usage.containers {
		name := container.name.trim_left('/')
		mut mounts_bytes := u64(0)
		for mount in container.mounts {
			mounts_bytes += mount.size_bytes
		}
		key := 'ctr:${name}'
		if name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			add_disk_total(mut totals_by_scope, 'cairn', container.rootfs_bytes, container.writable_bytes, mounts_bytes)
			add_disk_total(mut totals_by_scope, key, container.rootfs_bytes, container.writable_bytes, mounts_bytes)
			continue
		}
		app_uid, svc_uid, _ := db.attribute_service(name, svc_by_uid, services_by_app, app_uids)
		if app_uid == '' {
			add_disk_total(mut totals_by_scope, 'unmanaged', container.rootfs_bytes, container.writable_bytes, mounts_bytes)
			add_disk_total(mut totals_by_scope, key, container.rootfs_bytes, container.writable_bytes, mounts_bytes)
		} else {
			add_disk_total(mut totals_by_scope, app_uid, container.rootfs_bytes, container.writable_bytes, mounts_bytes)
			if svc_uid != '' {
				add_disk_total(mut totals_by_scope, 'svc:${svc_uid}', container.rootfs_bytes, container.writable_bytes, mounts_bytes)
			}
		}
	}
	now := time.now().unix()
	mut samples := []db.DiskSample{cap: totals_by_scope.len}
	for scope, total in totals_by_scope {
		samples << db.DiskSample{
			scope:          scope
			ts:             now
			rootfs_bytes:   total.rootfs
			writable_bytes: total.writable
			mounts_bytes:   total.mounts
			resolution:     'raw'
		}
	}
	store.record_disk_samples(samples)!
}

fn add_resource_total(mut totals map[string]ResourceTotals, scope string, cpu_milli i64, cpu_known bool, mem u64, mem_known bool) {
	mut total := totals[scope] or { ResourceTotals{} }
	if cpu_known {
		total.cpu_milli += cpu_milli
		total.cpu_known = true
	}
	if mem_known {
		total.mem += mem
		total.mem_known = true
	}
	totals[scope] = total
}

fn add_disk_total(mut totals map[string]DiskTotals, scope string, rootfs u64, writable u64, mounts u64) {
	mut total := totals[scope] or { DiskTotals{} }
	total.rootfs += rootfs
	total.writable += writable
	total.mounts += mounts
	totals[scope] = total
}

fn rollup_history(store &db.Client, now i64) ! {
	store.rollup_resource_samples(now - network_raw_retention_seconds, i64(3600), 'raw', 'hour')!
	store.rollup_resource_samples(now - network_hourly_retention_seconds, i64(86400), 'hour', 'day')!
	store.rollup_disk_samples(now - network_raw_retention_seconds, i64(3600), 'raw', 'hour')!
	store.rollup_disk_samples(now - network_hourly_retention_seconds, i64(86400), 'hour', 'day')!
}
