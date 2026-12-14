module web

import containerd
import db
import metrics
import net.http
import time

fn (s Server) metrics_page(user db.User) http.Response {
	host, _, count, down_rate, up_rate := s.metrics_data()
	return html_response(.ok, render_metrics_overview(host, count, metrics.format_rate(down_rate),
		metrics.format_rate(up_rate), user.username, s.auth_enabled))
}

fn (s Server) metrics_live() http.Response {
	host, _, count, down_rate, up_rate := s.metrics_data()
	return html_response(.ok, render_metrics_cards(host, count, metrics.format_rate(down_rate),
		metrics.format_rate(up_rate)))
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
		metrics.is_short_range(range_key)))
}

fn (s Server) metrics_data() (metrics.HostMetrics, []metrics.MetricsRow, int, f64, f64) {
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	mut svc_by_uid := map[string]db.Service{}
	mut services_by_app := map[string][]db.Service{}
	for app in apps {
		services := s.store.services(app.uid) or { []db.Service{} }
		services_by_app[app.uid] = services
		for service in services {
			svc_by_uid[service.uid] = service
		}
	}
	mut host := metrics.collect_host_totals()
	mut stats := []containerd.ContainerStats{}
	mut name_by_id := map[string]string{}
	mut cgroup_containers := []containerd.ContainerUsage{}
	mut has_cgroup := false
	if s.cgroup_enabled {
		sample := s.cgroup_fn() or { containerd.CgroupUsage{} }
		if sample.available {
			has_cgroup = true
			cgroup_containers = sample.containers
			host = metrics.HostMetrics{
				cpu_percent: sample.cpu_percent
				cores:       host.cores
				mem_used:    sample.mem_working_set
				mem_total:   host.mem_total
			}
		}
	}
	if !has_cgroup {
		host = metrics.collect_host_metrics()
		if s.stats_enabled {
			stats = s.stats_fn() or { []containerd.ContainerStats{} }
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
	return host, rows, count, down_rate, up_rate
}

fn (s Server) network_data(range_key string) []metrics.NetworkScopeData {
	since, bucket := s.network_range_bounds(range_key)
	apps := s.store.app_summaries() or { []db.AppSummary{} }
	mut scopes := []metrics.NetworkScopeData{cap: apps.len + 2}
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

fn (s Server) network_scope(scope string, label string, since i64, bucket i64) metrics.NetworkScopeData {
	data := s.network_service(scope, label, since, bucket)
	return metrics.NetworkScopeData{
		label:      data.label
		down_rate:  data.down_rate
		up_rate:    data.up_rate
		total_down: data.total_down
		total_up:   data.total_up
		points:     data.points
	}
}

fn (s Server) network_service(scope string, label string, since i64, bucket i64) metrics.NetworkServiceData {
	total_down, total_up := s.store.network_totals(scope, since) or { u64(0), u64(0) }
	down_rate, up_rate := s.network_live_rates(scope)
	return metrics.NetworkServiceData{
		label:      label
		down_rate:  down_rate
		up_rate:    up_rate
		total_down: total_down
		total_up:   total_up
		points:     s.store.network_series(scope, since, bucket) or { []db.NetworkPoint{} }
	}
}

fn (s Server) network_live_rates(scope string) (f64, f64) {
	return metrics.live_rates(s.store.network_latest(scope, 2) or { []db.NetworkSample{} })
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
