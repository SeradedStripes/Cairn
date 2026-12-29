module web

import auth
import db
import metrics
import time
import updater

const layout_template = $embed_file('html/layout.html').to_string()
const nav_template = $embed_file('html/nav.html').to_string()
const account_template = $embed_file('html/account/account.html').to_string()
const apps_template = $embed_file('html/apps/apps.html').to_string()
const app_template = $embed_file('html/apps/app.html').to_string()
const app_dashboard_template = $embed_file('html/apps/app_dashboard.html').to_string()
const app_nav_template = $embed_file('html/apps/app_nav.html').to_string()
const app_settings_template = $embed_file('html/apps/app_settings.html').to_string()
const app_environment_template = $embed_file('html/apps/app_environment.html').to_string()
const app_deployments_template = $embed_file('html/apps/app_deployments.html').to_string()
const metrics_template = $embed_file('html/metrics/metrics.html').to_string()
const metrics_cards_template = $embed_file('html/metrics/metrics_cards.html').to_string()
const metrics_nav_template = $embed_file('html/metrics/metrics_nav.html').to_string()
const metrics_resources_template = $embed_file('html/metrics/metrics_resources.html').to_string()
const metrics_network_template = $embed_file('html/metrics/metrics_network.html').to_string()
const metrics_network_fragment_template = $embed_file('html/metrics/metrics_network_fragment.html').to_string()
const metrics_disk_template = $embed_file('html/metrics/metrics_disk.html').to_string()
const app_storage_template = $embed_file('html/apps/app_storage.html').to_string()
const api_template = $embed_file('html/account/api.html').to_string()
const profile_template = $embed_file('html/account/profile.html').to_string()
const new_app_template = $embed_file('html/apps/app_new.html').to_string()
const deployments_template = $embed_file('html/deployments.html').to_string()
const server_nav_template = $embed_file('html/server/server_nav.html').to_string()
const server_overview_template = $embed_file('html/server/server_overview.html').to_string()
const server_access_template = $embed_file('html/server/server_access.html').to_string()
const server_registry_template = $embed_file('html/server/server_registry.html').to_string()
const server_routing_template = $embed_file('html/server/server_routing.html').to_string()
const server_cards_template = $embed_file('html/server/server_cards.html').to_string()
const live_script = $embed_file('js/live.js').to_string()
const new_app_script = $embed_file('js/new_app.js').to_string()
const sidebar_script = $embed_file('js/sidebar.js').to_string()
const login_template = $embed_file('html/setup/login.html').to_string()
const setup_template = $embed_file('html/setup/setup.html').to_string()
const not_found_template = $embed_file('html/errors/not_found.html').to_string()
const error_template = $embed_file('html/errors/error.html').to_string()
const stylesheet = $embed_file('css/style.css').to_string()

fn render(template string, values map[string]string) string {
	mut output := template
	for key, value in values {
		output = output.replace('{{${key}}}', escape_html(value))
	}
	return render_icons(output)
}

// render_section repeats a template block once per item.
// Item values are escaped like normal placeholders.
fn render_section(template string, section string, items []map[string]string) string {
	open := '{{#' + section + '}}'
	close := '{{/' + section + '}}'
	start := template.index(open) or { return template }
	end := template.index(close) or { return template }
	if end < start {
		return template
	}
	block := template[start + open.len..end]
	mut rows := ''
	for item in items {
		rows += render(block, item)
	}
	return template[..start] + rows + template[end + close.len..]
}

fn render_layout(title string, content string, nav string, account string) string {
	return render_layout_class(title, content, nav, account, '')
}

fn render_layout_class(title string, content string, nav string, account string, body_class string) string {
	output := layout_template.replace('{{title}}', escape_html(title)).replace('{{body_class}}',
		escape_html(body_class)).replace('{{nav}}', nav).replace('{{account}}',
		account).replace('{{version}}', escape_html(cairn_version_label())).replace('{{content}}',
		content)
	return render_icons(output)
}

fn cairn_version_label() string {
	version := updater.cairn_version
	if version.starts_with('v') {
		return version
	}
	return 'v${version}'
}

// format_load_time renders an elapsed duration in ns, ms, or s.
fn format_load_time(elapsed_ns i64) string {
	if elapsed_ns < 1000000 {
		if elapsed_ns < 0 {
			return '0 ns'
		}
		return '${elapsed_ns} ns'
	}
	if elapsed_ns < 1000000000 {
		return '${f64(elapsed_ns) / 1000000.0:.2f} ms'
	}
	seconds := f64(elapsed_ns) / 1000000000.0
	if seconds < 60.0 {
		return '${seconds:.2f} s'
	}
	minutes := int(seconds) / 60
	remaining := seconds - f64(minutes * 60)
	return '${minutes}m ${remaining:.1f}s'
}

fn render_navigation(current string) string {
	apps_active := if current == 'apps' { 'aria-current="page"' } else { '' }
	metrics_active := if current == 'metrics' { 'aria-current="page"' } else { '' }
	deployments_active := if current == 'deployments' {
		'aria-current="page"'
	} else {
		''
	}
	server_active := if current == 'server' { 'aria-current="page"' } else { '' }
	api_active := if current == 'api' { 'aria-current="page"' } else { '' }
	return nav_template.replace('{{apps_active}}', apps_active).replace('{{metrics_active}}',
		metrics_active).replace('{{deployments_active}}', deployments_active).replace('{{server_active}}',
		server_active).replace('{{api_active}}', api_active)
}

fn render_account(username string, auth_enabled bool) string {
	if !auth_enabled {
		return ''
	}
	return render(account_template, {
		'username': username
	})
}

fn render_apps(apps []db.AppSummary, username string, auth_enabled bool) string {
	mut content := render_section(apps_template, 'apps', app_rows(apps))
	content = render(content, {
		'empty_apps': if apps.len == 0 { 'No apps yet.' } else { '' }
	})
	return render_layout('Apps', content, render_navigation('apps'), render_account(username,
		auth_enabled))
}

fn render_app_dashboard(app db.App, current string, content string) string {
	overview_active := if current == 'overview' { 'aria-current="page"' } else { '' }
	environment_active := if current == 'environment' { 'aria-current="page"' } else { '' }
	deployments_active := if current == 'deployments' { 'aria-current="page"' } else { '' }
	storage_active := if current == 'storage' { 'aria-current="page"' } else { '' }
	settings_active := if current == 'settings' { 'aria-current="page"' } else { '' }
	nav := app_nav_template.replace('{{app_uid}}', app.uid).replace('{{app_name}}',
		escape_html(app.name)).replace('{{overview_active}}',
		overview_active).replace('{{environment_active}}', environment_active).replace('{{deployments_active}}',
		deployments_active).replace('{{storage_active}}', storage_active).replace('{{settings_active}}',
		settings_active)
	return app_dashboard_template.replace('{{app_nav}}', nav).replace('{{content}}', content)
}

fn render_app(app db.App, services []db.Service, current_states map[string]string, service_error string, username string, auth_enabled bool) string {
	mut content := render_section(app_template, 'services',
		service_rows(app.uid, services, current_states))
	content = render(content, {
		'app_uid':         app.uid
		'app_name':        app.name
		'app_description': app.description
		'compose':         app.compose
		'updated_at':      app.updated_at
		'service_error':   service_error
		'empty_services':  if services.len == 0 { 'No services yet.' } else { '' }
	})
	content = content.replace('{{lifecycle_actions}}', lifecycle_actions(app.uid, services))
	content = render_app_dashboard(app, 'overview', content)
	return render_layout(app.name, content, render_navigation('apps'), render_account(username,
		auth_enabled))
}

fn render_app_deployments(app db.App, services []db.Service, deployments []db.Deployment, username string, auth_enabled bool) string {
	mut service_names := map[string]string{}
	for service in services {
		service_names[service.uid] = service.name
	}
	mut content := render_section(app_deployments_template, 'deployments',
		deployment_rows(deployments, service_names))
	content = render(content, {
		'app_uid':           app.uid
		'app_name':          app.name
		'empty_deployments': if deployments.len == 0 { 'No deployments yet.' } else { '' }
	})
	content = render_app_dashboard(app, 'deployments', content)
	return render_layout('Deployments', content, render_navigation('apps'),
		render_account(username, auth_enabled))
}

fn render_app_settings(app db.App, services []db.Service, onion_by_service map[string]db.OnionIdentity, error_message string, username string, auth_enabled bool) string {
	mut content := render_section(app_settings_template, 'services', service_setting_rows(services,
		onion_by_service))
	content = render(content, {
		'app_uid':        app.uid
		'app_name':       app.name
		'name':           app.name
		'description':    app.description
		'compose':        app.compose
		'error':          error_message
		'empty_services': if services.len == 0 { 'No services yet.' } else { '' }
	})
	content = render_app_dashboard(app, 'settings', content)
	return render_layout('Settings', content, render_navigation('apps'), render_account(username,
		auth_enabled))
}

fn lifecycle_actions(app_uid string, services []db.Service) string {
	mut any_running := false
	mut any_stopped := false
	for service in services {
		if service.desired_state == 'running' {
			any_running = true
		} else {
			any_stopped = true
		}
	}
	uid := escape_html(app_uid)
	mut html := ''
	if services.len > 0 && any_stopped {
		html += '<form method="post" action="/apps/${uid}/start"><button type="submit">Start</button></form>'
	}
	if any_running {
		html += '<form method="post" action="/apps/${uid}/stop"><button type="submit">Stop</button></form>'
		html += '<form method="post" action="/apps/${uid}/restart"><button type="submit">Restart</button></form>'
	}
	if html == '' {
		return ''
	}
	return '<div class="app-actions">' + html + '</div>'
}

fn render_app_environment(app db.App, content string, error_message string, username string, auth_enabled bool) string {
	entries := parse_env_entries(content) or { []EnvEntry{} }
	mut content_out := render_section(app_environment_template, 'variables',
		env_rows(entries))
	content_out = render(content_out, {
		'app_uid':         app.uid
		'app_name':        app.name
		'env':             content
		'error':           error_message
		'empty_variables': if entries.len == 0 { 'No variables yet.' } else { '' }
	})
	content_out = render_app_dashboard(app, 'environment', content_out)
	return render_layout('Environment', content_out, render_navigation('apps'),
		render_account(username, auth_enabled))
}

fn env_rows(entries []EnvEntry) []map[string]string {
	mut rows := []map[string]string{cap: entries.len}
	for entry in entries {
		rows << {
			'env_key':   entry.key
			'env_value': entry.value
		}
	}
	return rows
}

fn service_setting_rows(services []db.Service, onion_by_service map[string]db.OnionIdentity) []map[string]string {
	mut rows := []map[string]string{cap: services.len}
	for service in services {
		rows << {
			'service_uid':             service.uid
			'service_name':            service.name
			'service_image':           display(service.image)
			'service_rolling':         if service.rolling { 'yes' } else { 'no' }
			'service_https':           if service.https { 'yes' } else { 'no' }
			'service_http':            service_http_label(service)
			'service_tcp':             route_label(service.tcp_routes)
			'service_udp':             route_label(service.udp_routes)
			'service_rolling_checked': if service.rolling { 'checked' } else { '' }
			'service_https_checked':   if service.https { 'checked' } else { '' }
			'service_http_host':       service.http_host
			'service_http_port':       if service.http_port == 0 {
				''
			} else {
				service.http_port.str()
			}
			'service_tcp_routes':      service.tcp_routes
			'service_udp_routes':      service.udp_routes
			'service_tor':             service_tor_label(service,
				onion_by_service[service.uid] or { db.OnionIdentity{} })
			'service_tor_checked':     if service.tor_enabled { 'checked' } else { '' }
			'service_tor_port':        if service.tor_port == 0 {
				''
			} else {
				service.tor_port.str()
			}
			'service_tor_hostname':    if service.tor_enabled {
				(onion_by_service[service.uid] or { db.OnionIdentity{} }).hostname
			} else {
				''
			}
		}
	}
	return rows
}

fn service_tor_label(service db.Service, identity db.OnionIdentity) string {
	if !service.tor_enabled {
		return '-'
	}
	if identity.hostname != '' {
		return identity.hostname
	}
	return 'yes'
}

fn service_http_label(service db.Service) string {
	if service.http_host == '' && service.http_port == 0 {
		return '-'
	}
	if service.http_port == 0 {
		return service.http_host
	}
	return '${service.http_host}:${service.http_port}'
}

fn route_label(routes string) string {
	lines := routes.split_into_lines().filter(it.trim_space() != '')
	if lines.len == 0 {
		return '-'
	}
	return lines.map(it.trim_space()).join(', ')
}

fn render_new_app(name string, description string, compose string, error_message string, username string, auth_enabled bool) string {
	content := render(new_app_template, {
		'name':        name
		'description': description
		'compose':     compose
		'error':       error_message
	})
	return render_layout('New app', content, render_navigation('apps'), render_account(username,
		auth_enabled))
}

fn render_recent_deployments(deployments []db.DeploymentSummary, username string, auth_enabled bool) string {
	mut content := render_section(deployments_template, 'deployments', summary_rows(deployments))
	content = render(content, {
		'empty_deployments': if deployments.len == 0 { 'No deployments yet.' } else { '' }
	})
	return render_layout('Deployments', content, render_navigation('deployments'),
		render_account(username, auth_enabled))
}

fn render_server_cards(info ServerInfo, status updater.ServerUpdateStatus, auth_enabled bool) string {
	available_version := if status.available_version == '' { '-' } else { status.available_version }
	check_form_class := if !auth_enabled || status.status in ['checking', 'updating'] {
		'update-action-hidden'
	} else {
		''
	}
	update_available := auth_enabled && status.status == 'available'
		&& status.available_version != '' && status.available_version != status.current_version
	update_form_class := if update_available {
		''
	} else {
		'update-action-hidden'
	}
	// The info card already shows the current version, so only list the available one when it is actually newer.
	available_row_class := if update_available { '' } else { ' update-action-hidden' }
	return render(server_cards_template, {
		'server_name':         info.name
		'version':             status.current_version
		'uptime':              info.uptime
		'cpu_percent':         info.cpu_percent
		'memory_used':         info.memory_used
		'memory_total':        info.memory_total
		'memory_percent':      info.memory_percent
		'available_version':   available_version
		'available_row_class': available_row_class
		'update_message':      status.message
		'check_form_class':    check_form_class
		'update_form_class':   update_form_class
	})
}

fn render_server_nav(current string) string {
	overview_active := if current == 'overview' { 'aria-current="page"' } else { '' }
	access_active := if current == 'access' { 'aria-current="page"' } else { '' }
	registry_active := if current == 'registry' { 'aria-current="page"' } else { '' }
	routing_active := if current == 'routing' { 'aria-current="page"' } else { '' }
	return server_nav_template.replace('{{overview_active}}', overview_active).replace('{{access_active}}',
		access_active).replace('{{registry_active}}', registry_active).replace('{{routing_active}}',
		routing_active)
}

fn render_server_dashboard(current string, content string) string {
	return app_dashboard_template.replace('{{app_nav}}', render_server_nav(current)).replace('{{content}}',
		content)
}

fn render_server_overview(info ServerInfo, status updater.ServerUpdateStatus, username string, auth_enabled bool) string {
	content := server_overview_template.replace('{{server_cards}}',
		render_server_cards(info, status, auth_enabled))
	return render_layout('Server', render_server_dashboard('overview', content),
		render_navigation('server'), render_account(username, auth_enabled))
}

fn render_server_access(email string, error_message string, expose TraefikExpose, expose_error string, username string, auth_enabled bool) string {
	mut content := server_access_template.replace('{{letsencrypt_email}}', escape_html(email))
	content = content.replace('{{letsencrypt_error}}', escape_html(error_message))
	content = content.replace('{{traefik_expose_error}}', escape_html(expose_error))
	content = content.replace('{{traefik_expose_url}}', escape_html(expose.url))
	content = content.replace('{{traefik_expose_enabled_checked}}',
		if expose.enabled { 'checked' } else { '' })
	content = content.replace('{{traefik_expose_https_checked}}',
		if expose.https { 'checked' } else { '' })
	return render_layout('Server access', render_server_dashboard('access', content),
		render_navigation('server'), render_account(username, auth_enabled))
}

fn render_server_registry(registry RegistryAuthView, username string, auth_enabled bool) string {
	mut content := server_registry_template.replace('{{registry_username}}', escape_html(registry.username))
	content = content.replace('{{registry_status}}',
		if registry.configured { 'configured' } else { 'not configured' })
	content = content.replace('{{registry_error}}', escape_html(registry.error))
	return render_layout('Server registry', render_server_dashboard('registry', content),
		render_navigation('server'), render_account(username, auth_enabled))
}

fn render_server_routing(entrypoints []db.TraefikEntrypoint, entrypoint_error string, username string, auth_enabled bool) string {
	mut content := render_section(server_routing_template, 'entrypoints', entrypoint_rows(entrypoints))
	content = content.replace('{{entrypoint_error}}', escape_html(entrypoint_error))
	content = content.replace('{{empty_entrypoints}}',
		if entrypoints.len == 0 { 'No custom entrypoints yet.' } else { '' })
	return render_layout('Server routing', render_server_dashboard('routing', content),
		render_navigation('server'), render_account(username, auth_enabled))
}

// TraefikExpose is the Serve through Traefik form state.
struct TraefikExpose {
	enabled bool
	url     string
	https   bool
}

// RegistryAuthView is the GitHub registry credentials form state.
struct RegistryAuthView {
	username   string
	configured bool
	error      string
}

fn entrypoint_rows(entrypoints []db.TraefikEntrypoint) []map[string]string {
	mut rows := []map[string]string{cap: entrypoints.len}
	for entrypoint in entrypoints {
		rows << {
			'entrypoint_name':    entrypoint.name
			'entrypoint_address': entrypoint.address
		}
	}
	return rows
}

fn render_metrics_dashboard(current string, content string, username string, auth_enabled bool) string {
	overview_active := if current == 'overview' { 'aria-current="page"' } else { '' }
	resources_active := if current == 'resources' { 'aria-current="page"' } else { '' }
	network_active := if current == 'network' { 'aria-current="page"' } else { '' }
	disk_active := if current == 'disk' { 'aria-current="page"' } else { '' }
	nav := metrics_nav_template.replace('{{overview_active}}', overview_active).replace('{{resources_active}}',
		resources_active).replace('{{network_active}}', network_active).replace('{{disk_active}}',
		disk_active)
	wrapped := app_dashboard_template.replace('{{app_nav}}', nav).replace('{{content}}', content)
	return render_layout('Metrics', wrapped, render_navigation('metrics'), render_account(username,
		auth_enabled))
}

fn render_metrics_overview(host metrics.HostMetrics, container_count int, network_down string, network_up string, username string, auth_enabled bool) string {
	content := metrics_template.replace('{{metrics_cards}}',
		render_metrics_cards(host, container_count, network_down, network_up))
	return render_metrics_dashboard('overview', content, username, auth_enabled)
}

fn render_metrics_cards(host metrics.HostMetrics, container_count int, network_down string, network_up string) string {
	memory_percent := if host.mem_total > 0 {
		'${f64(host.mem_used) * 100.0 / f64(host.mem_total):.1f}%'
	} else {
		'-'
	}
	return render(metrics_cards_template, {
		'system_cpu':            '${host.cpu_percent:.1f}%'
		'system_cores':          host.cores.str()
		'system_memory_used':    metrics.format_bytes(host.mem_used)
		'system_memory_total':   metrics.format_bytes(host.mem_total)
		'system_memory_percent': memory_percent
		'container_count':       container_count.str()
		'network_down':          network_down
		'network_up':            network_up
	})
}

fn render_metrics_resources(rows []metrics.MetricsRow, range_key string, username string, auth_enabled bool) string {
	content := metrics_resources_template.replace('{{range_links}}',
		range_links(range_key, '/metrics/resources')).replace('{{range_key}}', range_key).replace('{{metrics_table}}',
		render_metrics_table(rows, metrics.is_short_range(range_key)))
	return render_metrics_dashboard('resources', content, username, auth_enabled)
}

fn render_metrics_disk(rows []metrics.DiskRow, totals metrics.DiskTotals, range_key string, username string, auth_enabled bool) string {
	content := metrics_disk_template.replace('{{range_links}}',
		range_links(range_key, '/metrics/disk')).replace('{{disk_cards}}', render_disk_cards(totals)).replace('{{disk_table}}',
		render_disk_table(rows, metrics.is_short_range(range_key)))
	return render_metrics_dashboard('disk', content, username, auth_enabled)
}

fn render_disk_cards(totals metrics.DiskTotals) string {
	return '<div class="stat-grid">' +
		'<article class="stat-card"><span class="stat-label">Container rootfs</span><strong class="stat-value">${metrics.format_bytes(totals.rootfs)}</strong><small class="stat-sub">includes image layers</small></article>' +
		'<article class="stat-card"><span class="stat-label">Writable layers</span><strong class="stat-value">${metrics.format_bytes(totals.writable)}</strong></article>' +
		'<article class="stat-card"><span class="stat-label">Mounts and volumes</span><strong class="stat-value">${metrics.format_bytes(totals.mounts)}</strong></article>' +
		'<article class="stat-card"><span class="stat-label">Images</span><strong class="stat-value">${metrics.format_bytes(totals.images)}</strong><small class="stat-sub">unique local images</small></article>' +
		'</div>'
}

fn render_disk_table(rows []metrics.DiskRow, short_time bool) string {
	mut html := '<div class="table-wrap"><table class="metrics resources-table"><thead><tr><th></th><th>Resource</th><th>Rootfs</th><th>Writable</th><th>Mounts</th><th>Total</th><th>Graph</th></tr></thead><tbody>'
	for row in rows {
		mut toggle := ''
		if row.services.len > 0 {
			toggle = '<details class="deployment-details"><summary class="deployment-toggle" aria-label="Toggle service details"><span aria-hidden="true">›</span></summary></details>'
		}
		graph_toggle := '<details class="deployment-details graph-details"><summary class="deployment-toggle" aria-label="Toggle graph">▥</summary></details>'
		html += '<tr class="deployment-row resource-row"><td>${toggle}</td><td>${escape_html(row.label)}</td><td>${metrics.format_bytes(row.rootfs)}</td><td>${metrics.format_bytes(row.writable)}</td><td>${metrics.format_bytes(row.mounts)}</td><td>${metrics.format_bytes(row.total)}</td><td>${graph_toggle}</td></tr>'
		html += disk_detail_row(row, short_time)
	}
	html += '</tbody></table></div>'
	return html
}

fn disk_detail_row(row metrics.DiskRow, short_time bool) string {
	mut html := '<tr class="deployment-error-row network-detail-row"><td colspan="7">'
	html += disk_chart(row.points, row.label, short_time)
	if row.services.len > 0 {
		html += '<div class="table-wrap"><table class="metrics network-services"><thead><tr><th></th><th>Service</th><th>Rootfs</th><th>Writable</th><th>Mounts</th><th>Total</th><th>Graph</th></tr></thead><tbody>'
		for service in row.services {
			service_graph_toggle := '<details class="deployment-details graph-details"><summary class="deployment-toggle" aria-label="Toggle service graph">▥</summary></details>'
			html += '<tr class="deployment-row network-service-row"><td><details class="deployment-details"><summary class="deployment-toggle" aria-label="Toggle service graph details"><span aria-hidden="true">›</span></summary></details></td><td>${escape_html(service.name)}</td><td>${metrics.format_bytes(service.rootfs)}</td><td>${metrics.format_bytes(service.writable)}</td><td>${metrics.format_bytes(service.mounts)}</td><td>${metrics.format_bytes(service.total)}</td><td>${service_graph_toggle}</td></tr>'
			mut lines := ''
			for line in service.containers {
				lines += '<li>${escape_html(line).replace('\n', '<br>')}</li>'
			}
			html += '<tr class="deployment-error-row service-graph-row"><td colspan="7"><ul class="resource-services">${lines}</ul>${disk_chart(service.points, service.name, short_time)}</td></tr>'
		}
		html += '</tbody></table></div>'
	}
	html += '</td></tr>'
	return html
}

fn render_app_storage(app db.App, row metrics.DiskRow, range_key string, username string, auth_enabled bool) string {
	mut content := render(app_storage_template, {
		'app_uid':  app.uid
		'app_name': app.name
	})
	cards := '<div class="stat-grid">' +
		'<article class="stat-card"><span class="stat-label">Container rootfs</span><strong class="stat-value">${metrics.format_bytes(row.rootfs)}</strong><small class="stat-sub">includes image layers</small></article>' +
		'<article class="stat-card"><span class="stat-label">Writable layers</span><strong class="stat-value">${metrics.format_bytes(row.writable)}</strong></article>' +
		'<article class="stat-card"><span class="stat-label">Mounts and volumes</span><strong class="stat-value">${metrics.format_bytes(row.mounts)}</strong></article>' +
		'<article class="stat-card"><span class="stat-label">Total</span><strong class="stat-value">${metrics.format_bytes(row.total)}</strong><small class="stat-sub">rootfs plus mounts</small></article>' +
		'</div>'
	content = content.replace('{{range_links}}', range_links(range_key, '/apps/${app.uid}/storage')).replace('{{storage_cards}}', cards).replace('{{storage_table}}',
		render_disk_table([row], metrics.is_short_range(range_key)))
	content = render_app_dashboard(app, 'storage', content)
	return render_layout('Storage', content, render_navigation('apps'), render_account(username,
		auth_enabled))
}

fn render_api(tokens []db.ApiToken, new_token string, error_message string, username string, auth_enabled bool) string {
	mut content := render(api_template, {
		'error': error_message
	})
	token_html := if new_token == '' {
		''
	} else {
		'<details class="token-reveal"><summary>Show token</summary><p class="meta">Copy it now. Only its hash is stored, so it cannot be shown again.</p><code>${escape_html(new_token)}</code></details>'
	}
	content = content.replace('{{permission_options}}',
		api_permission_options([])).replace('{{new_token}}', token_html).replace('{{tokens_section}}',
		api_tokens_section(tokens))
	return render_layout('API', content, render_navigation('api'), render_account(username,
		auth_enabled))
}

fn api_tokens_section(tokens []db.ApiToken) string {
	if tokens.len == 0 {
		return '<p class="empty">No tokens yet.</p>'
	}
	mut html := '<div class="table-wrap"><table class="api-tokens"><thead><tr><th></th><th>Name</th><th>Permissions</th><th>Created</th><th></th></tr></thead><tbody>'
	for token in tokens {
		mut chips := ''
		for permission in token.permission_list() {
			chips += '<span class="permission-chip">${escape_html(permission)}</span>'
		}
		if chips == '' {
			chips = '<span class="meta">-</span>'
		}
		html += '<tr class="service-row"><td><details class="deployment-details"><summary class="deployment-toggle" aria-label="Edit permissions"><span aria-hidden="true">›</span></summary></details></td>'
		html += '<td>${escape_html(token.name)}</td><td>${chips}</td><td>${escape_html(token.created_at)}</td>'
		html += '<td><form method="post" action="/api/tokens/${token.uid}/delete"><button class="compact-button" type="submit">Revoke</button></form></td></tr>'
		html += '<tr class="service-edit-row"><td colspan="5"><form class="token-perms" method="post" action="/api/tokens/${token.uid}/permissions">'
		html += '<div class="token-perm-grid">${api_permission_options(token.permission_list())}</div>'
		html += '<div class="service-edit-actions"><button type="submit">Save</button><a class="button-link" href="/api">Cancel</a></div>'
		html += '</form></td></tr>'
	}
	html += '</tbody></table></div>'
	return html
}

fn render_metrics_table(rows []metrics.MetricsRow, short_time bool) string {
	mut html := '<div class="table-wrap"><table class="metrics resources-table"><thead><tr><th></th><th>Resource</th><th>CPU</th><th>Memory</th><th>Graph</th></tr></thead><tbody>'
	for row in rows {
		mut toggle := ''
		if row.services.len > 0 {
			toggle = '<details class="deployment-details"><summary class="deployment-toggle" aria-label="Toggle service details"><span aria-hidden="true">›</span></summary></details>'
		}
		graph_toggle := '<details class="deployment-details graph-details"><summary class="deployment-toggle" aria-label="Toggle graph">▥</summary></details>'
		html += '<tr class="deployment-row resource-row"><td>${toggle}</td><td>${escape_html(row.label)}</td><td>${row.cpu:.1f}%</td><td>${metrics.format_bytes(row.mem)}</td><td>${graph_toggle}</td></tr>'
		html += resource_detail_row(row, short_time)
	}
	html += '</tbody></table></div>'
	return html
}

fn resource_detail_row(row metrics.MetricsRow, short_time bool) string {
	mut html := '<tr class="deployment-error-row network-detail-row"><td colspan="5">'
	html += resource_charts(row.points, row.label, short_time)
	if row.services.len > 0 {
		html += '<div class="table-wrap"><table class="metrics network-services"><thead><tr><th></th><th>Service</th><th>CPU</th><th>Memory</th><th>Graph</th></tr></thead><tbody>'
		for service in row.services {
			service_graph_toggle := '<details class="deployment-details graph-details"><summary class="deployment-toggle" aria-label="Toggle service graph">▥</summary></details>'
			html += '<tr class="deployment-row network-service-row"><td><details class="deployment-details"><summary class="deployment-toggle" aria-label="Toggle service graph details"><span aria-hidden="true">›</span></summary></details></td><td>${escape_html(service.name)}</td><td>${service.cpu:.1f}%</td><td>${metrics.format_bytes(service.mem)}</td><td>${service_graph_toggle}</td></tr>'
			html += '<tr class="deployment-error-row service-graph-row"><td colspan="5">${resource_charts(service.points, service.name, short_time)}</td></tr>'
		}
		html += '</tbody></table></div>'
	}
	html += '</td></tr>'
	return html
}

fn render_metrics_network(scopes []metrics.NetworkScopeData, range_key string, username string, auth_enabled bool) string {
	mut content := metrics_network_template.replace('{{range_links}}', range_links(range_key, '/metrics/network'))
	content = content.replace('{{network_fragment}}',
		render_network_fragment(scopes, range_key == '24h' || range_key == '7d'))
	content = content.replace('{{range_key}}', range_key)
	return render_metrics_dashboard('network', content, username, auth_enabled)
}

fn render_network_fragment(scopes []metrics.NetworkScopeData, short_time bool) string {
	system := scopes[0]
	mut content := render(metrics_network_fragment_template, {
		'network_down_speed': metrics.format_rate(system.down_rate)
		'network_up_speed':   metrics.format_rate(system.up_rate)
		'network_down_total': metrics.format_bytes(system.total_down)
		'network_up_total':   metrics.format_bytes(system.total_up)
	})
	content = content.replace('{{network_graph}}', network_graph(system.points, 'Server network', short_time))
	content = content.replace('{{network_table}}', network_table(scopes, short_time))
	return content
}

fn network_table(scopes []metrics.NetworkScopeData, short_time bool) string {
	mut html := '<div class="table-wrap"><table class="metrics"><thead><tr><th></th><th>Resource</th><th>Download</th><th>Upload</th><th>Total down</th><th>Total up</th><th>Graph</th></tr></thead><tbody>'
	for scope in scopes {
		mut toggle := ''
		if scope.services.len > 0 {
			toggle = '<details class="deployment-details"><summary class="deployment-toggle" aria-label="Toggle service details"><span aria-hidden="true">›</span></summary></details>'
		}
		graph_toggle := '<details class="deployment-details graph-details"><summary class="deployment-toggle" aria-label="Toggle graph">▥</summary></details>'
		html += '<tr class="deployment-row resource-row"><td>${toggle}</td><td>${escape_html(scope.label)}</td><td>${metrics.format_rate(scope.down_rate)}</td><td>${metrics.format_rate(scope.up_rate)}</td><td>${metrics.format_bytes(scope.total_down)}</td><td>${metrics.format_bytes(scope.total_up)}</td><td>${graph_toggle}</td></tr>'
		html += network_detail_row(scope, short_time)
	}
	html += '</tbody></table></div>'
	return html
}

fn network_detail_row(scope metrics.NetworkScopeData, short_time bool) string {
	mut html := '<tr class="deployment-error-row network-detail-row"><td colspan="7">'
	html += network_graph(scope.points, scope.label, short_time)
	if scope.services.len > 0 {
		html += '<div class="table-wrap"><table class="metrics network-services"><thead><tr><th></th><th>Service</th><th>Download</th><th>Upload</th><th>Total down</th><th>Total up</th><th>Graph</th></tr></thead><tbody>'
		for service in scope.services {
			service_graph_toggle := '<details class="deployment-details graph-details"><summary class="deployment-toggle" aria-label="Toggle service graph">▥</summary></details>'
			html += '<tr class="deployment-row network-service-row"><td><details class="deployment-details"><summary class="deployment-toggle" aria-label="Toggle service graph details"><span aria-hidden="true">›</span></summary></details></td><td>${escape_html(service.label)}</td><td>${metrics.format_rate(service.down_rate)}</td><td>${metrics.format_rate(service.up_rate)}</td><td>${metrics.format_bytes(service.total_down)}</td><td>${metrics.format_bytes(service.total_up)}</td><td>${service_graph_toggle}</td></tr>'
			html += '<tr class="deployment-error-row service-graph-row"><td colspan="7">${network_graph(service.points, service.label, short_time)}</td></tr>'
		}
		html += '</tbody></table></div>'
	}
	html += '</td></tr>'
	return html
}

struct ChartSeries {
	label  string
	color  string
	values []f64
}

fn network_graph(points []db.NetworkPoint, label string, short_time bool) string {
	if points.len == 0 {
		return '<p class="meta">No network data recorded yet for this range.</p>'
	}
	mut timestamps := []i64{cap: points.len}
	mut down := []f64{cap: points.len}
	mut up := []f64{cap: points.len}
	for point in points {
		timestamps << point.ts
		down << f64(point.rx)
		up << f64(point.tx)
	}
	series := [
		ChartSeries{ label: 'Download', color: '#f472b6', values: down },
		ChartSeries{ label: 'Upload', color: '#b3a0ae', values: up },
	]
	return line_graph(timestamps, series, 'bytes', short_time, '${label} network graph',
		'No network data recorded yet for this range.')
}

fn resource_charts(points []db.ResourcePoint, label string, short_time bool) string {
	if points.len == 0 {
		return '<p class="meta">No CPU or memory history recorded yet for this range.</p>'
	}
	mut timestamps := []i64{cap: points.len}
	mut cpu := []f64{cap: points.len}
	mut mem := []f64{cap: points.len}
	for point in points {
		timestamps << point.ts
		cpu << f64(point.cpu_milli) / 1000.0
		mem << f64(point.mem_bytes)
	}
	cpu_series := [ChartSeries{ label: 'CPU', color: '#f472b6', values: cpu }]
	mem_series := [ChartSeries{ label: 'Memory', color: '#b3a0ae', values: mem }]
	return line_graph(timestamps, cpu_series, 'percent', short_time, '${label} CPU',
		'No CPU or memory history recorded yet for this range.') +
		line_graph(timestamps, mem_series, 'bytes', short_time, '${label} memory',
			'No CPU or memory history recorded yet for this range.')
}

fn disk_chart(points []db.DiskPoint, label string, short_time bool) string {
	if points.len == 0 {
		return '<p class="meta">No disk history recorded yet for this range.</p>'
	}
	mut timestamps := []i64{cap: points.len}
	mut total := []f64{cap: points.len}
	mut rootfs := []f64{cap: points.len}
	mut writable := []f64{cap: points.len}
	mut mounts := []f64{cap: points.len}
	for point in points {
		timestamps << point.ts
		total << f64(point.rootfs_bytes + point.mounts_bytes)
		rootfs << f64(point.rootfs_bytes)
		writable << f64(point.writable_bytes)
		mounts << f64(point.mounts_bytes)
	}
	series := [
		ChartSeries{ label: 'Total', color: '#f472b6', values: total },
		ChartSeries{ label: 'Rootfs', color: '#b3a0ae', values: rootfs },
		ChartSeries{ label: 'Writable', color: '#f9a8d4', values: writable },
		ChartSeries{ label: 'Mounts', color: '#8a6d84', values: mounts },
	]
	return line_graph(timestamps, series, 'bytes', short_time, '${label} disk usage',
		'No disk history recorded yet for this range.')
}

fn line_graph(timestamps []i64, series []ChartSeries, axis string, short_time bool, aria_label string, empty_message string) string {
	if timestamps.len == 0 {
		return '<p class="meta">${empty_message}</p>'
	}
	mut max_value := 1.0
	for item in series {
		for value in item.values {
			if value > max_value {
				max_value = value
			}
		}
	}
	if axis == 'percent' {
		max_value = nice_percent_max(max_value)
	}
	mut svg := '<svg class="network-graph" viewBox="0 0 640 240" role="img" aria-label="${escape_html(aria_label)}">'
	mut legend_x := 60
	for item in series {
		svg += '<rect x="${legend_x}" y="6" width="12" height="5" fill="${item.color}"/><text x="${legend_x + 16}" y="14" font-size="11" fill="#f5eaf2">${escape_html(item.label)}</text>'
		legend_x += 24 + item.label.len * 7
	}
	for step in [0, 25, 50, 75, 100] {
		y := 204 - int(f64(step) / 100.0 * 168.0)
		value := max_value * f64(step) / 100.0
		svg += '<line x1="60" y1="${y}" x2="620" y2="${y}" stroke="#3d2c3a" stroke-width="1"/>'
		svg += '<text x="56" y="${y + 3}" font-size="10" fill="#b3a0ae" text-anchor="end">${axis_label(value, axis)}</text>'
	}
	svg += '<line x1="60" y1="36" x2="60" y2="204" stroke="#3d2c3a" stroke-width="1"/>'
	svg += '<line x1="60" y1="204" x2="620" y2="204" stroke="#3d2c3a" stroke-width="1"/>'
	mut indexes := [0]
	if timestamps.len > 2 {
		indexes << timestamps.len / 2
	}
	if timestamps.len > 1 {
		indexes << timestamps.len - 1
	}
	for pos, index in indexes {
		x := graph_x(index, timestamps.len)
		t := time.unix(int(timestamps[index]))
		text := if short_time { t.hhmm() } else { t.md() }
		mut anchor := 'middle'
		if timestamps.len == 1 {
			anchor = 'middle'
		} else if pos == 0 {
			anchor = 'start'
		} else if pos == indexes.len - 1 {
			anchor = 'end'
		}
		svg += '<text x="${x}" y="222" font-size="10" fill="#b3a0ae" text-anchor="${anchor}">${text}</text>'
	}
	for item in series {
		svg += '<polyline fill="none" stroke="${item.color}" stroke-width="2" points="${series_line(item.values, max_value)}"/>'
	}
	svg += '</svg>'
	return svg
}

fn graph_x(index int, count int) int {
	if count == 1 {
		return 340
	}
	return 60 + int(f64(index) * 560.0 / f64(count - 1))
}

fn series_line(values []f64, max_value f64) string {
	mut coords := ''
	for i, value in values {
		x := graph_x(i, values.len)
		y := int(204.0 - (value / max_value) * 168.0)
		coords += '${x},${y} '
	}
	return coords.trim_space()
}

// nice_percent_max rounds a percentage axis maximum up to a readable step.
fn nice_percent_max(max_value f64) f64 {
	for step in [1.0, 2.0, 5.0, 10.0, 20.0, 25.0, 50.0, 100.0, 200.0, 250.0, 500.0, 1000.0] {
		if max_value <= step {
			return step
		}
	}
	return f64(int(max_value / 500.0) + 1) * 500.0
}

fn axis_label(value f64, axis string) string {
	if axis == 'percent' {
		if value == f64(int(value)) {
			return '${int(value)}%'
		}
		return '${value:.1f}%'
	}
	return axis_format(u64(value))
}

fn axis_format(bytes u64) string {
	if bytes >= 1073741824 {
		return '${f64(bytes) / 1073741824.0:.1f}G'
	}
	if bytes >= 1048576 {
		return '${int(f64(bytes) / 1048576.0 + 0.5)}M'
	}
	if bytes >= 1024 {
		return '${int(f64(bytes) / 1024.0 + 0.5)}K'
	}
	return '${bytes}B'
}

fn range_links(current string, base string) string {
	ranges := [
		['24h', 'Last day'],
		['7d', 'Last week'],
		['30d', 'Last month'],
		['90d', 'Last 3 months'],
		['180d', 'Last 6 months'],
		['365d', 'Last year'],
		['all', 'All time'],
	]
	mut html := ''
	for range in ranges {
		active := if range[0] == current { ' aria-current="page"' } else { '' }
		html += '<a href="${base}?range=${range[0]}"${active}>${range[1]}</a>'
	}
	return html
}

fn render_login(username string, error_message string) string {
	content := render(login_template, {
		'username': username
		'error':    error_message
	})
	return render_layout_class('Sign in', content, '', '', 'login-page')
}

fn render_profile(user db.User, username string, auth_enabled bool) string {
	role := if user.is_admin { 'Administrator' } else { 'Member' }
	content := render(profile_template, {
		'profile_username': user.username
		'profile_role':     role
		'profile_team':     display(user.team)
		'profile_created':  display(user.created_at)
	})
	return render_layout('Profile', content, render_navigation(''), render_account(username,
		auth_enabled))
}

fn render_setup(username string, error_message string) string {
	content := render(setup_template, {
		'username':   username
		'error':      error_message
		'min_length': auth.min_password_length.str()
	})
	return render_layout('Set up Cairn', content, '', '')
}

fn render_not_found() string {
	return render_layout('Not found', not_found_template, '', '')
}

fn render_error() string {
	return render_layout('Error', error_template, '', '')
}

fn app_rows(apps []db.AppSummary) []map[string]string {
	mut rows := []map[string]string{cap: apps.len}
	for app in apps {
		rows << {
			'app_uid':         app.uid
			'app_name':        app.name
			'app_description': app.description
			'service_count':   service_count_label(app.service_count)
			'updated_at':      app.updated_at
		}
	}
	return rows
}

fn service_rows(app_uid string, services []db.Service, current_states map[string]string) []map[string]string {
	mut rows := []map[string]string{cap: services.len}
	for service in services {
		rolling := if service.rolling { 'yes' } else { 'no' }
		states := current_states[service.uid] or { 'not deployed' }
		rows << {
			'app_uid':         app_uid
			'service_uid':     service.uid
			'service_name':    service.name
			'service_image':   display(service.image)
			'service_rolling': rolling
			'service_state':   states
			'service_updated': service.updated_at
		}
	}
	return rows
}

fn deployment_rows(deployments []db.Deployment, service_names map[string]string) []map[string]string {
	mut rows := []map[string]string{cap: deployments.len}
	for deployment in deployments {
		rows << {
			'deployment_service':  service_names[deployment.service_uid] or {
				deployment.service_uid
			}
			'deployment_image':    display(deployment.image)
			'deployment_action':   deployment.action.str()
			'deployment_status':   deployment.status.str()
			'deployment_error':    if deployment.error == '' {
				'No error recorded.'
			} else {
				deployment.error
			}
			'deployment_started':  deployment.created_at
			'deployment_finished': display(deployment.finished_at)
		}
	}
	return rows
}

fn summary_rows(deployments []db.DeploymentSummary) []map[string]string {
	mut rows := []map[string]string{cap: deployments.len}
	for deployment in deployments {
		rows << {
			'deployment_app_uid':  deployment.app_uid
			'deployment_app':      deployment.app_name
			'deployment_service':  deployment.service_name
			'deployment_image':    display(deployment.image)
			'deployment_status':   deployment.status.str()
			'deployment_error':    if deployment.error == '' {
				'No error recorded.'
			} else {
				deployment.error
			}
			'deployment_started':  deployment.created_at
			'deployment_finished': display(deployment.finished_at)
		}
	}
	return rows
}

fn display(value string) string {
	return if value == '' { '-' } else { value }
}

fn service_count_label(count int) string {
	return if count == 1 { '1 service' } else { '${count} services' }
}

fn escape_html(value string) string {
	return value.replace('&', '&amp;').replace('"', '&quot;').replace("'", '&#39;').replace('<',
		'&lt;').replace('>', '&gt;')
}
