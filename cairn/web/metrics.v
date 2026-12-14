module web

import containerd
import db
import net.http
import os
import time

struct HostMetrics {
	cpu_percent f64
	mem_used    u64
	mem_total   u64
}

struct MetricsRow {
	label     string
	cpu       f64
	mem_bytes u64
}

fn (s Server) metrics_page(user db.User) http.Response {
	host, _, count := s.metrics_data()
	return html_response(.ok, render_metrics_overview(host, count, user.username, s.auth_enabled))
}

fn (s Server) metrics_live() http.Response {
	host, _, count := s.metrics_data()
	return html_response(.ok, render_metrics_cards(host, count))
}

fn (s Server) metrics_resources_page(user db.User) http.Response {
	host, rows, _ := s.metrics_data()
	return html_response(.ok, render_metrics_resources(host, rows, user.username, s.auth_enabled))
}

fn (s Server) metrics_resources_live() http.Response {
	host, rows, _ := s.metrics_data()
	return html_response(.ok, render_metrics_table(host, rows))
}

fn (s Server) metrics_data() (HostMetrics, []MetricsRow, int) {
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	mut svc_app := map[string]string{}
	mut app_uids := map[string]bool{}
	for app in apps {
		app_uids[app.uid] = true
		for service in s.store.services(app.uid) or { []db.Service{} } {
			svc_app[service.uid] = app.uid
		}
	}
	mut stats := []containerd.ContainerStats{}
	if s.stats_enabled {
		stats = s.stats_fn() or { []containerd.ContainerStats{} }
	}
	mut cpu_by_app := map[string]f64{}
	mut mem_by_app := map[string]u64{}
	mut unmanaged_cpu := 0.0
	mut unmanaged_mem := u64(0)
	for stat in stats {
		name := stat.name.trim_left('/')
		if name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			continue
		}
		cpu := parse_percent(stat.cpu_percent)
		mem := parse_mem_usage(stat.mem_usage)
		app_uid := attribute_container(name, svc_app, app_uids)
		if app_uid != '' {
			cpu_by_app[app_uid] = (cpu_by_app[app_uid] or { 0.0 }) + cpu
			mem_by_app[app_uid] = (mem_by_app[app_uid] or { u64(0) }) + mem
		} else {
			unmanaged_cpu += cpu
			unmanaged_mem += mem
		}
	}
	mut rows := []MetricsRow{cap: apps.len + 1}
	for app in apps {
		rows << MetricsRow{
			label:     app.name
			cpu:       cpu_by_app[app.uid] or { 0.0 }
			mem_bytes: mem_by_app[app.uid] or { u64(0) }
		}
	}
	rows << MetricsRow{
		label:     'Unmanaged'
		cpu:       unmanaged_cpu
		mem_bytes: unmanaged_mem
	}
	return s.host_metrics(), rows, stats.len
}

fn attribute_container(name string, svc_app map[string]string, app_uids map[string]bool) string {
	if !name.starts_with('cairn-') {
		return ''
	}
	rest := name[6..]
	if rest.len <= 26 {
		return ''
	}
	candidate := rest[..26]
	if rest[26] == `-` {
		app_uid := svc_app[candidate] or { '' }
		if app_uid != '' {
			return app_uid
		}
	}
	if app_uids[candidate] {
		return candidate
	}
	return ''
}

fn (s Server) host_metrics() HostMetrics {
	mem_used, mem_total := meminfo_totals()
	return HostMetrics{
		cpu_percent: host_cpu_percent()
		mem_used:    mem_used
		mem_total:   mem_total
	}
}

fn host_cpu_percent() f64 {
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
	return busy * 100.0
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
