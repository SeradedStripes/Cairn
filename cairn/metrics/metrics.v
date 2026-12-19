module metrics

import containerd
import db
import os
import runtime
import time

pub struct HostMetrics {
pub:
	cpu_percent f64
	cores       int
	mem_used    u64
	mem_total   u64
}

pub struct MetricsRow {
pub mut:
	scope    string
	label    string
	cpu      f64
	mem      u64
	services []ServiceMetricsRow
	points   []db.ResourcePoint
}

pub struct ServiceMetricsRow {
pub mut:
	scope  string
	name   string
	cpu    f64
	mem    u64
	points []db.ResourcePoint
}

// AggregateInput carries everything resource aggregation needs.
pub struct AggregateInput {
pub:
	apps            []db.AppSummary
	services_by_app map[string][]db.Service
	svc_by_uid      map[string]db.Service
	stats           []containerd.ContainerStats
	name_by_id      map[string]string
	cgroup          []containerd.ContainerUsage
	has_cgroup      bool
}

struct UsageEntry {
	name string
	cpu  f64
	mem  u64
}

// collect_host_totals reads host memory totals and core count without sampling CPU.
pub fn collect_host_totals() HostMetrics {
	mem_used, mem_total := meminfo_totals()
	return HostMetrics{
		cores:     runtime.nr_cpus()
		mem_used:  mem_used
		mem_total: mem_total
	}
}

// sample_host_cpu_percent samples busy CPU in core-normalized percent.
pub fn sample_host_cpu_percent(cores int) f64 {
	return host_cpu_percent(cores)
}

// collect_host_metrics samples host CPU and memory totals.
pub fn collect_host_metrics() HostMetrics {
	totals := collect_host_totals()
	return HostMetrics{
		cpu_percent: host_cpu_percent(totals.cores)
		cores:       totals.cores
		mem_used:    totals.mem_used
		mem_total:   totals.mem_total
	}
}

// aggregate_resources sums container usage per app and computes the host-only residual.
pub fn aggregate_resources(input AggregateInput, host HostMetrics) []MetricsRow {
	mut app_uids := map[string]bool{}
	for app in input.apps {
		app_uids[app.uid] = true
	}
	mut cpu_by_app := map[string]f64{}
	mut mem_by_app := map[string]u64{}
	mut cpu_by_service := map[string]f64{}
	mut mem_by_service := map[string]u64{}
	mut unmanaged_cpu := 0.0
	mut unmanaged_mem := u64(0)
	mut unmanaged_rows := []ServiceMetricsRow{}
	mut cairn_cpu := 0.0
	mut cairn_mem := u64(0)
	mut cairn_rows := []ServiceMetricsRow{}
	mut entries := []UsageEntry{cap: input.stats.len + input.cgroup.len}
	if input.has_cgroup {
		for usage in input.cgroup {
			entries << UsageEntry{
				name: usage.name.trim_left('/')
				cpu:  usage.cpu_percent
				mem:  usage.mem_working_set
			}
		}
	} else {
		for stat in input.stats {
			entries << UsageEntry{
				name: resolve_stat_name(stat, input.name_by_id)
				cpu:  parse_percent(stat.cpu_percent)
				mem:  parse_mem_usage(stat.mem_usage)
			}
		}
	}
	for entry in entries {
		name := entry.name
		cpu := entry.cpu
		mem := entry.mem
		if name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			cairn_cpu += cpu
			cairn_mem += mem
			cairn_rows << ServiceMetricsRow{
				scope: 'ctr:${name}'
				name:  name
				cpu:   cpu
				mem:   mem
			}
			continue
		}
		app_uid, _, svc_name := db.attribute_service(name, input.svc_by_uid,
			input.services_by_app, app_uids)
		if app_uid != '' {
			cpu_by_app[app_uid] = (cpu_by_app[app_uid] or { 0.0 }) + cpu
			mem_by_app[app_uid] = (mem_by_app[app_uid] or { u64(0) }) + mem
			if svc_name != '' {
				key := '${app_uid}|${svc_name}'
				cpu_by_service[key] = (cpu_by_service[key] or { 0.0 }) + cpu
				mem_by_service[key] = (mem_by_service[key] or { u64(0) }) + mem
			}
		} else {
			unmanaged_cpu += cpu
			unmanaged_mem += mem
			unmanaged_rows << ServiceMetricsRow{
				scope: 'ctr:${name}'
				name:  name
				cpu:   cpu
				mem:   mem
			}
		}
	}
	mut container_cpu := cairn_cpu + unmanaged_cpu
	mut container_mem := cairn_mem + unmanaged_mem
	for _, cpu in cpu_by_app {
		container_cpu += cpu
	}
	for _, mem in mem_by_app {
		container_mem += mem
	}
	residual_cpu := if host.cpu_percent > container_cpu {
		host.cpu_percent - container_cpu
	} else {
		0.0
	}
	residual_mem := if host.mem_used > container_mem {
		host.mem_used - container_mem
	} else {
		u64(0)
	}
	mut rows := []MetricsRow{cap: input.apps.len + 2}
	rows << MetricsRow{
		scope: 'system'
		label: 'System (host only)'
		cpu:   residual_cpu
		mem:   residual_mem
	}
	for app in input.apps {
		mut service_rows := []ServiceMetricsRow{}
		for service in input.services_by_app[app.uid] or { []db.Service{} } {
			key := '${app.uid}|${service.name}'
			if cpu_by_service[key] == 0.0 && (mem_by_service[key] or { u64(0) }) == 0 {
				continue
			}
			service_rows << ServiceMetricsRow{
				scope: 'svc:${service.uid}'
				name:  service.name
				cpu:   cpu_by_service[key] or { 0.0 }
				mem:   mem_by_service[key] or { u64(0) }
			}
		}
		rows << MetricsRow{
			scope:    app.uid
			label:    app.name
			cpu:      cpu_by_app[app.uid] or { 0.0 }
			mem:      mem_by_app[app.uid] or { u64(0) }
			services: service_rows
		}
	}
	cairn_rows.sort(a.name < b.name)
	rows << MetricsRow{
		scope:    'cairn'
		label:    'Cairn'
		cpu:      cairn_cpu
		mem:      cairn_mem
		services: cairn_rows
	}
	unmanaged_rows.sort(a.name < b.name)
	rows << MetricsRow{
		scope:    'unmanaged'
		label:    'Unmanaged'
		cpu:      unmanaged_cpu
		mem:      unmanaged_mem
		services: unmanaged_rows
	}
	return rows
}

// resolve_stat_name maps a stats row to the full container name by ID prefix.
// Some nerdctl versions truncate the stats Name field.
pub fn resolve_stat_name(stat containerd.ContainerStats, name_by_id map[string]string) string {
	if stat.id != '' {
		for id, full_name in name_by_id {
			if id.starts_with(stat.id) {
				return full_name
			}
		}
	}
	return stat.name.trim_left('/')
}

// parse_percent parses a percentage string such as 12.5%.
pub fn parse_percent(value string) f64 {
	return value.trim_space().trim_right('%').f64()
}

// parse_mem_usage parses the used side of a stats memory value.
pub fn parse_mem_usage(value string) u64 {
	used := value.all_before('/').trim_space()
	units := ['TiB', 'GiB', 'MiB', 'KiB', 'TB', 'GB', 'MB', 'KB', 'B']
	multipliers := [u64(1099511627776), u64(1073741824), u64(1048576), u64(1024), u64(1000000000000),
		u64(1000000000), u64(1000000), u64(1000), u64(1)]
	for i, unit in units {
		if used.ends_with(unit) {
			number := used[..used.len - unit.len].trim_space().f64()
			return u64(number * f64(multipliers[i]))
		}
	}
	return 0
}

// format_bytes renders a byte count with a binary suffix.
pub fn format_bytes(bytes u64) string {
	if bytes >= 1073741824 {
		return '${f64(bytes) / 1073741824.0:.1f} GiB'
	}
	if bytes >= 1048576 {
		return '${f64(bytes) / 1048576.0:.1f} MiB'
	}
	if bytes >= 1024 {
		return '${f64(bytes) / 1024.0:.1f} KiB'
	}
	return '${bytes} B'
}

// format_rate renders a byte-per-second rate.
pub fn format_rate(bytes_per_sec f64) string {
	return '${format_bytes(u64(bytes_per_sec))}/s'
}

// host_cpu_percent returns busy CPU in core-normalized percent.
// A value of 100% means one whole core is busy.
fn host_cpu_percent(cores int) f64 {
	first_total, first_idle := read_cpu_stat() or { return 0.0 }
	time.sleep(100 * time.millisecond)
	second_total, second_idle := read_cpu_stat() or { return 0.0 }
	total_delta := second_total - first_total
	if total_delta <= 0 {
		return 0.0
	}
	busy := 1.0 - (second_idle - first_idle) / total_delta
	if busy < 0 {
		return 0.0
	}
	core_count := if cores < 1 { 1 } else { cores }
	return busy * 100.0 * f64(core_count)
}

fn read_cpu_stat() !(f64, f64) {
	content := os.read_file('/proc/stat')!
	for line in content.split_into_lines() {
		if line.starts_with('cpu ') {
			fields := line.split(' ').filter(it != '')
			if fields.len < 6 {
				return error('unexpected /proc/stat format')
			}
			mut total := 0.0
			for field in fields[1..] {
				total += field.f64()
			}
			idle := fields[4].f64() + fields[5].f64()
			return total, idle
		}
	}
	return error('cpu line not found in /proc/stat')
}

fn meminfo_totals() (u64, u64) {
	content := os.read_file('/proc/meminfo') or { return u64(0), u64(0) }
	mut total := u64(0)
	mut available := u64(0)
	for line in content.split_into_lines() {
		if line.starts_with('MemTotal:') {
			total = meminfo_kb(line)
		} else if line.starts_with('MemAvailable:') {
			available = meminfo_kb(line)
		}
	}
	if total == 0 || available > total {
		return u64(0), total
	}
	return total - available, total
}

fn meminfo_kb(line string) u64 {
	parts := line.split(':')
	if parts.len != 2 {
		return 0
	}
	fields := parts[1].trim_space().split(' ')
	if fields.len == 0 {
		return 0
	}
	return fields[0].u64() * 1024
}
