module web

import containerd
import db
import metrics
import net.http
import time

fn (mut s Server) metrics_page(user db.User) http.Response {
	host, _, count, down_rate, up_rate := s.metrics_data()
	return html_response(.ok, render_metrics_overview(host, count, metrics.format_rate(down_rate),
		metrics.format_rate(up_rate), user.username, s.auth_enabled))
}

fn (mut s Server) metrics_live() http.Response {
	host, _, count, down_rate, up_rate := s.metrics_data()
	return html_response(.ok, render_metrics_cards(host, count, metrics.format_rate(down_rate),
		metrics.format_rate(up_rate)))
}

fn (mut s Server) metrics_resources_page(req http.Request, user db.User) http.Response {
	range_key := network_range_key(req)
	return html_response(.ok, render_metrics_resources(s.resource_rows(range_key), range_key,
		user.username, s.auth_enabled))
}

fn (mut s Server) metrics_resources_live(req http.Request) http.Response {
	range_key := network_range_key(req)
	return html_response(.ok, render_metrics_table(s.resource_rows(range_key),
		metrics.is_short_range(range_key)))
}

// resource_rows attaches recorded CPU/memory history to the live resource rows.
fn (mut s Server) resource_rows(range_key string) []metrics.MetricsRow {
	_, mut rows, _, _, _ := s.metrics_data()
	mut scopes := []string{}
	for row in rows {
		if row.scope != '' {
			scopes << row.scope
		}
		for service in row.services {
			if service.scope != '' {
				scopes << service.scope
			}
		}
	}
	since, bucket := s.resource_range_bounds(range_key)
	mut by_scope := map[string][]db.ResourcePoint{}
	for point in s.store.resource_series_for_scopes(scopes, since, bucket) or { []db.ResourceSeriesPoint{} } {
		by_scope[point.scope] << db.ResourcePoint{
			ts:        point.ts
			cpu_milli: point.cpu_milli
			mem_bytes: point.mem_bytes
		}
	}
	for i in 0 .. rows.len {
		rows[i].points = by_scope[rows[i].scope] or { []db.ResourcePoint{} }
		for j in 0 .. rows[i].services.len {
			scope := rows[i].services[j].scope
			rows[i].services[j].points = by_scope[scope] or { []db.ResourcePoint{} }
		}
	}
	return rows
}

fn (s Server) resource_range_bounds(range_key string) (i64, i64) {
	mut first := i64(0)
	if range_key == 'all' {
		first = s.store.resource_first_ts() or { i64(0) }
	}
	return metrics.range_bounds(range_key, time.now().unix(), first)
}

fn (s Server) disk_range_bounds(range_key string) (i64, i64) {
	mut first := i64(0)
	if range_key == 'all' {
		first = s.store.disk_first_ts() or { i64(0) }
	}
	since, bucket := metrics.range_bounds(range_key, time.now().unix(), first)
	// Disk samples arrive every 15 minutes, so finer buckets only add gaps.
	return since, if bucket < 900 { i64(900) } else { bucket }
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
		metrics.is_short_range(range_key)))
}

fn (mut s Server) metrics_disk_page(req http.Request, user db.User) http.Response {
	range_key := network_range_key(req)
	rows, totals := s.disk_data(range_key)
	return html_response(.ok, render_metrics_disk(rows, totals, range_key, user.username,
		s.auth_enabled))
}

fn (mut s Server) app_storage_page(req http.Request, uid string, user db.User) http.Response {
	app := s.store.app_by_uid(uid) or { return not_found() }
	range_key := network_range_key(req)
	rows, _ := s.disk_data(range_key)
	mut app_row := metrics.DiskRow{ uid: app.uid, label: app.name }
	for row in rows {
		if row.uid == app.uid {
			app_row = row
			break
		}
	}
	return html_response(.ok, render_app_storage(app, app_row, range_key, user.username,
		s.auth_enabled))
}

// disk_data aggregates measured container and image disk usage.
// Raw measurements are cached for a minute because du walks can be slow.
fn (mut s Server) disk_data(range_key string) ([]metrics.DiskRow, metrics.DiskTotals) {
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	mut svc_by_uid := map[string]db.Service{}
	mut services_by_app := map[string][]db.Service{}
	for service in s.store.all_services() or { []db.Service{} } {
		services_by_app[service.app_uid] << service
		svc_by_uid[service.uid] = service
	}
	mut usage := containerd.DiskUsage{}
	if s.disk_enabled {
		now := time.now().unix()
		if s.disk_cache_unix > 0 && now - s.disk_cache_unix < 60 {
			usage = s.disk_cache
		} else {
			usage = s.disk_fn() or { containerd.DiskUsage{} }
			if usage.available {
				s.disk_cache = usage
				s.disk_cache_unix = now
			}
		}
	}
	mut scopes := ['cairn', 'unmanaged']
	for app in apps {
		scopes << app.uid
		for service in services_by_app[app.uid] or { []db.Service{} } {
			scopes << 'svc:${service.uid}'
		}
	}
	for container in usage.containers {
		scopes << 'ctr:${container.name.trim_left('/')}'
	}
	since, bucket := s.disk_range_bounds(range_key)
	mut points_by_scope := map[string][]db.DiskPoint{}
	for point in s.store.disk_series_for_scopes(scopes, since, bucket) or { []db.DiskSeriesPoint{} } {
		points_by_scope[point.scope] << db.DiskPoint{
			ts:             point.ts
			rootfs_bytes:   point.rootfs_bytes
			writable_bytes: point.writable_bytes
			mounts_bytes:   point.mounts_bytes
		}
	}
	return metrics.aggregate_disk(metrics.DiskInput{
		apps:            apps
		services_by_app: services_by_app
		svc_by_uid:      svc_by_uid
		containers:      usage.containers
		images:          usage.images
		points_by_scope: points_by_scope
	})
}

fn (mut s Server) metrics_data() (metrics.HostMetrics, []metrics.MetricsRow, int, f64, f64) {
	started := time.now().unix_nano()
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	mut svc_by_uid := map[string]db.Service{}
	mut services_by_app := map[string][]db.Service{}
	for service in s.store.all_services() or { []db.Service{} } {
		services_by_app[service.app_uid] << service
		svc_by_uid[service.uid] = service
	}
	mut host := metrics.collect_host_totals()
	mut stats := []containerd.ContainerStats{}
	mut name_by_id := map[string]string{}
	mut cgroup_containers := []containerd.ContainerUsage{}
	mut has_cgroup := false
	mut cgroup_ms := i64(0)
	mut stats_ms := i64(0)
	mut host_cpu_ms := i64(0)
	if s.cgroup_enabled {
		cgroup_started := time.now().unix_nano()
		// Reuse samples younger than 2s so concurrent tabs and polls share one
		// ps/scan/inspect pass and one 100ms CPU sampling window.
		mut sample := containerd.CgroupUsage{}
		if s.cgroup_cache_nano > 0 && cgroup_started - s.cgroup_cache_nano < 2000000000 {
			sample = s.cgroup_cache
		} else {
			sample = s.cgroup_fn() or { containerd.CgroupUsage{} }
			s.cgroup_cache = sample
			s.cgroup_cache_nano = cgroup_started
		}
		cgroup_ms = (time.now().unix_nano() - cgroup_started) / 1000000
		if sample.available {
			has_cgroup = true
			cgroup_containers = sample.containers
			host = metrics.HostMetrics{
				cpu_percent: if sample.cpu_available {
					sample.cpu_percent
				} else {
					metrics.sample_host_cpu_percent(host.cores)
				}
				cores:       host.cores
				mem_used:    if sample.mem_available && sample.mem_working_set > 0 {
					sample.mem_working_set
				} else {
					host.mem_used
				}
				mem_total:   host.mem_total
			}
		}
	}
	if !has_cgroup {
		host_started := time.now().unix_nano()
		host = metrics.collect_host_metrics()
		host_cpu_ms = (time.now().unix_nano() - host_started) / 1000000
		if s.stats_enabled {
			stats_started := time.now().unix_nano()
			stats = s.stats_fn() or { []containerd.ContainerStats{} }
			stats_ms = (time.now().unix_nano() - stats_started) / 1000000
		}
		if s.containers_enabled {
			for container in s.containers_fn() or { []containerd.Container{} } {
				name_by_id[container.id] = container.name.trim_left('/')
			}
		}
	}
	rows := metrics.aggregate_resources(metrics.AggregateInput{
		apps:            apps
		services_by_app: services_by_app
		svc_by_uid:      svc_by_uid
		stats:           stats
		name_by_id:      name_by_id
		cgroup:          cgroup_containers
		has_cgroup:      has_cgroup
	}, host)
	count := if has_cgroup { cgroup_containers.len } else { stats.len }
	down_rate, up_rate := s.network_live_rates('system')
	total_ms := (time.now().unix_nano() - started) / 1000000
	if total_ms > 800 {
		eprintln('cairn web: metrics_data slow total=${total_ms}ms cgroup=${cgroup_ms}ms stats=${stats_ms}ms host_cpu=${host_cpu_ms}ms has_cgroup=${has_cgroup}')
	}
	return host, rows, count, down_rate, up_rate
}

fn (s Server) network_data(range_key string) []metrics.NetworkScopeData {
	since, bucket := s.network_range_bounds(range_key)
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	ctr_scopes := s.store.network_scopes_with_prefix('ctr:') or { []string{} }
	mut services_by_app := map[string][]db.Service{}
	for service in s.store.all_services() or { []db.Service{} } {
		services_by_app[service.app_uid] << service
	}
	mut scope_ids := ['system', 'cairn', 'unmanaged']
	for app in apps {
		scope_ids << app.uid
		for service in services_by_app[app.uid] or { []db.Service{} } {
			scope_ids << 'svc:${service.uid}'
		}
	}
	scope_ids << ctr_scopes
	mut totals_by_scope := map[string]db.NetworkTotals{}
	for total in s.store.network_totals_for_scopes(scope_ids, since) or { []db.NetworkTotals{} } {
		totals_by_scope[total.scope] = total
	}
	mut points_by_scope := map[string][]db.NetworkPoint{}
	for point in s.store.network_series_for_scopes(scope_ids, since, bucket) or { []db.NetworkSeriesPoint{} } {
		points_by_scope[point.scope] << db.NetworkPoint{ ts: point.ts, rx: point.rx, tx: point.tx }
	}
	mut recent_by_scope := map[string][]db.NetworkSample{}
	recent_since := time.now().unix() - 900
	for sample in s.store.network_recent_for_scopes(scope_ids, recent_since) or { []db.NetworkSample{} } {
		if recent_by_scope[sample.scope].len < 2 {
			recent_by_scope[sample.scope] << sample
		}
	}
	mut scopes := []metrics.NetworkScopeData{cap: apps.len + 2}
	scopes << s.network_scope_from('system', 'System', totals_by_scope, points_by_scope,
		recent_by_scope)
	for app in apps {
		mut scope := s.network_scope_from(app.uid, app.name, totals_by_scope, points_by_scope,
			recent_by_scope)
		for service in services_by_app[app.uid] or { []db.Service{} } {
			scope.services << s.network_service_from('svc:${service.uid}', service.name,
				totals_by_scope, points_by_scope, recent_by_scope)
		}
		scopes << scope
	}
	mut cairn_scope := s.network_scope_from('cairn', 'Cairn', totals_by_scope, points_by_scope,
		recent_by_scope)
	mut unmanaged := s.network_scope_from('unmanaged', 'Unmanaged', totals_by_scope,
		points_by_scope, recent_by_scope)
	for ctr_scope in ctr_scopes {
		ctr_name := ctr_scope[4..]
		service_data := s.network_service_from(ctr_scope, ctr_name, totals_by_scope, points_by_scope,
			recent_by_scope)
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

fn (s Server) network_scope_from(scope string, label string, totals map[string]db.NetworkTotals, points map[string][]db.NetworkPoint, recent map[string][]db.NetworkSample) metrics.NetworkScopeData {
	data := s.network_service_from(scope, label, totals, points, recent)
	return metrics.NetworkScopeData{
		label:      data.label
		down_rate:  data.down_rate
		up_rate:    data.up_rate
		total_down: data.total_down
		total_up:   data.total_up
		points:     data.points
	}
}

fn (s Server) network_service_from(scope string, label string, totals map[string]db.NetworkTotals, points map[string][]db.NetworkPoint, recent map[string][]db.NetworkSample) metrics.NetworkServiceData {
	total := totals[scope] or { db.NetworkTotals{} }
	down_rate, up_rate := metrics.live_rates(recent[scope] or { []db.NetworkSample{} })
	return metrics.NetworkServiceData{
		label:      label
		down_rate:  down_rate
		up_rate:    up_rate
		total_down: total.down
		total_up:   total.up
		points:     points[scope] or { []db.NetworkPoint{} }
	}
}

fn (s Server) network_live_rates(scope string) (f64, f64) {
	recent_since := time.now().unix() - 900
	samples := s.store.network_recent_for_scopes([scope], recent_since) or { []db.NetworkSample{} }
	mut latest := []db.NetworkSample{}
	for sample in samples {
		if sample.scope == scope && latest.len < 2 {
			latest << sample
		}
	}
	return metrics.live_rates(latest)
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
	mut first := i64(0)
	if range_key == 'all' {
		first = s.store.network_first_ts('system') or { i64(0) }
	}
	return metrics.range_bounds(range_key, time.now().unix(), first)
}
