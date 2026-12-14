module web

import containerd
import db
import net.http
import os
import runtime
import time

struct HostMetrics {
	cpu_percent f64
	cores       int
	mem_used    u64
	mem_total   u64
}

struct MetricsRow {
	label    string
	cpu      f64
	mem      u64
	services []ServiceMetricsRow
}

struct ServiceMetricsRow {
	name string
	cpu  f64
	mem  u64
}

struct NetworkScopeData {
mut:
	label      string
	down_rate  f64
	up_rate    f64
	total_down u64
	total_up   u64
	points     []db.NetworkPoint
	services   []NetworkServiceData
}

struct NetworkServiceData {
	label      string
	down_rate  f64
	up_rate    f64
	total_down u64
	total_up   u64
	points     []db.NetworkPoint
}

fn (s Server) metrics_page(user db.User) http.Response {
	host, _, count, down_rate, up_rate := s.metrics_data()
	return html_response(.ok, render_metrics_overview(host, count, format_rate(down_rate),
		format_rate(up_rate), user.username, s.auth_enabled))
}

fn (s Server) metrics_live() http.Response {
	host, _, count, down_rate, up_rate := s.metrics_data()
	return html_response(.ok, render_metrics_cards(host, count, format_rate(down_rate),
		format_rate(up_rate)))
}

fn (s Server) metrics_resources_page(user db.User) http.Response {
	_, rows, _, _, _ := s.metrics_data()
	return html_response(.ok, render_metrics_resources(rows, user.username, s.auth_enabled))
}

fn (s Server) metrics_resources_live() http.Response {
	_, rows, _, _, _ := s.metrics_data()
	return html_response(.ok, render_metrics_table(rows))
}

fn (s Server) metrics_network_page(req http.Request, user db.User) http.Response {
	range_key := network_range_key(req)
	scopes := s.network_data(range_key)
	return html_response(.ok, render_metrics_network(scopes, range_key, user.username,
		s.auth_enabled))
}

fn (s Server) metrics_network_live(req http.Request) http.Response {
	range_key := network_range_key(req)
	return html_response(.ok, render_network_fragment(s.network_data(range_key),
		range_key == '24h' || range_key == '7d'))
}

fn (s Server) metrics_data() (HostMetrics, []MetricsRow, int, f64, f64) {
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	mut svc_by_uid := map[string]db.Service{}
	mut services_by_app := map[string][]db.Service{}
	mut app_uids := map[string]bool{}
	for app in apps {
		app_uids[app.uid] = true
		services := s.store.services(app.uid) or { []db.Service{} }
		services_by_app[app.uid] = services
		for service in services {
			svc_by_uid[service.uid] = service
		}
	}
	mut stats := []containerd.ContainerStats{}
	if s.stats_enabled {
		stats = s.stats_fn() or { []containerd.ContainerStats{} }
	}
	mut name_by_id := map[string]string{}
	if s.containers_enabled {
		for container in s.containers_fn() or { []containerd.Container{} } {
			name_by_id[container.id] = container.name.trim_left('/')
		}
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
	for stat in stats {
		name := resolve_stat_name(stat, name_by_id)
		cpu := parse_percent(stat.cpu_percent)
		mem := parse_mem_usage(stat.mem_usage)
		if name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			cairn_cpu += cpu
			cairn_mem += mem
			cairn_rows << ServiceMetricsRow{
				name: name
				cpu:  cpu
				mem:  mem
			}
			continue
		}
		app_uid, _, svc_name := db.attribute_service(name, svc_by_uid, services_by_app, app_uids)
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
				name: name
				cpu:  cpu
				mem:  mem
			}
		}
	}
	host := s.host_metrics()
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
	mut rows := []MetricsRow{cap: apps.len + 2}
	rows << MetricsRow{
		label: 'System (host only)'
		cpu:   residual_cpu
		mem:   residual_mem
	}
	for app in apps {
		mut service_rows := []ServiceMetricsRow{}
		for service in services_by_app[app.uid] or { []db.Service{} } {
			key := '${app.uid}|${service.name}'
			if cpu_by_service[key] == 0.0 && (mem_by_service[key] or { u64(0) }) == 0 {
				continue
			}
			service_rows << ServiceMetricsRow{
				name: service.name
				cpu:  cpu_by_service[key] or { 0.0 }
				mem:  mem_by_service[key] or { u64(0) }
			}
		}
		rows << MetricsRow{
			label:    app.name
			cpu:      cpu_by_app[app.uid] or { 0.0 }
			mem:      mem_by_app[app.uid] or { u64(0) }
			services: service_rows
		}
	}
	cairn_rows.sort(a.name < b.name)
	rows << MetricsRow{
		label:    'Cairn'
		cpu:      cairn_cpu
		mem:      cairn_mem
		services: cairn_rows
	}
	unmanaged_rows.sort(a.name < b.name)
	rows << MetricsRow{
		label:    'Unmanaged'
		cpu:      unmanaged_cpu
		mem:      unmanaged_mem
		services: unmanaged_rows
	}
	down_rate, up_rate := s.network_live_rates('system')
	return host, rows, stats.len, down_rate, up_rate
}

fn (s Server) network_data(range_key string) []NetworkScopeData {
	since, bucket := s.network_range_bounds(range_key)
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	mut scopes := []NetworkScopeData{cap: apps.len + 2}
	scopes << s.network_scope('system', 'System', since, bucket)
	for app in apps {
		mut scope := s.network_scope(app.uid, app.name, since, bucket)
		for service in s.store.services(app.uid) or { []db.Service{} } {
			scope.services << s.network_service('svc:${service.uid}', service.name, since, bucket)
		}
		scopes << scope
	}
	mut cairn_scope := s.network_scope('cairn', 'Cairn', since, bucket)
	mut unmanaged := s.network_scope('unmanaged', 'Unmanaged', since, bucket)
	for ctr_scope in s.store.network_scopes_with_prefix('ctr:') or { []string{} } {
		ctr_name := ctr_scope[4..]
		service_data := s.network_service(ctr_scope, ctr_name, since, bucket)
		if ctr_name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			cairn_scope.services << service_data
		} else {
			unmanaged.services << service_data
		}
	}
	scopes << cairn_scope
	scopes << unmanaged
	return scopes
}

fn (s Server) network_scope(scope string, label string, since i64, bucket i64) NetworkScopeData {
	data := s.network_service(scope, label, since, bucket)
	return NetworkScopeData{
		label:      data.label
		down_rate:  data.down_rate
		up_rate:    data.up_rate
		total_down: data.total_down
		total_up:   data.total_up
		points:     data.points
	}
}

fn (s Server) network_service(scope string, label string, since i64, bucket i64) NetworkServiceData {
	total_down, total_up := s.store.network_totals(scope, since) or { u64(0), u64(0) }
	down_rate, up_rate := s.network_live_rates(scope)
	return NetworkServiceData{
		label:      label
		down_rate:  down_rate
		up_rate:    up_rate
		total_down: total_down
		total_up:   total_up
		points:     s.store.network_series(scope, since, bucket) or { []db.NetworkPoint{} }
	}
}

fn (s Server) network_live_rates(scope string) (f64, f64) {
	samples := s.store.network_latest(scope, 2) or { []db.NetworkSample{} }
	if samples.len < 2 {
		return 0.0, 0.0
	}
	latest := samples[0]
	previous := samples[1]
	seconds := latest.ts - previous.ts
	if seconds <= 0 {
		return 0.0, 0.0
	}
	return f64(latest.rx_delta) / f64(seconds), f64(latest.tx_delta) / f64(seconds)
}

fn network_range_key(req http.Request) string {
	mut query := ''
	idx := req.url.index('?') or { -1 }
	if idx >= 0 {
		query = req.url[idx + 1..]
	}
	for pair in query.split('&') {
		parts := pair.split_nth('=', 2)
		if parts.len == 2 && parts[0] == 'range' {
			return match parts[1] {
				'7d', '30d', '90d', '180d', '365d', 'all' { parts[1] }
				else { '24h' }
			}
		}
	}
	return '24h'
}

fn (s Server) network_range_bounds(range_key string) (i64, i64) {
	now := time.now().unix()
	match range_key {
		'7d' {
			return now - 7 * 86400, i64(3600)
		}
		'30d' {
			return now - 30 * 86400, i64(21600)
		}
		'90d' {
			return now - 90 * 86400, i64(86400)
		}
		'180d' {
			return now - 180 * 86400, i64(172800)
		}
		'365d' {
			return now - 365 * 86400, i64(604800)
		}
		'all' {
			first := s.store.network_first_ts('system') or { i64(0) }
			span := now - first
			mut bucket := (span + 119) / 120
			if bucket < 86400 {
				bucket = 86400
			}
			bucket = ((bucket + 86399) / 86400) * 86400
			return first, bucket
		}
		else {
			return now - 86400, i64(300)
		}
	}
}

// resolve_stat_name maps a stats row to the full container name by ID prefix.
// Some nerdctl versions truncate the stats Name field.
fn resolve_stat_name(stat containerd.ContainerStats, name_by_id map[string]string) string {
	if stat.id != '' {
		for id, full_name in name_by_id {
			if id.starts_with(stat.id) {
				return full_name
			}
		}
	}
	return stat.name.trim_left('/')
}

fn (s Server) host_metrics() HostMetrics {
	mem_used, mem_total := meminfo_totals()
	cores := runtime.nr_cpus()
	return HostMetrics{
		cpu_percent: host_cpu_percent(cores)
		cores:       cores
		mem_used:    mem_used
		mem_total:   mem_total
	}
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

fn parse_percent(value string) f64 {
	return value.trim_space().trim_right('%').f64()
}

fn parse_mem_usage(value string) u64 {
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

fn format_bytes(bytes u64) string {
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
