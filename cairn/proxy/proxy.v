module proxy

import db
import json2
import os
import yaml

pub struct Manager {
pub:
	dynamic_dir string
	network     string
	enabled     bool
pub mut:
	data_dir     string
	acme_enabled bool
}

pub struct PortRoute {
pub:
	entrypoint string
	port       int
}

// ServiceRoutes is the Traefik routing configured for one service in Settings.
pub struct ServiceRoutes {
pub:
	uid        string
	http_host  string
	http_port  int
	https      bool
	tcp        []PortRoute
	udp        []PortRoute
	onion_host string
}

pub fn new(dynamic_dir string, network string, enabled bool) Manager {
	return Manager{
		dynamic_dir: dynamic_dir
		network:     network
		enabled:     enabled
	}
}

// parse_service_routes validates the routing fields stored on a service.
pub fn parse_service_routes(service db.Service) !ServiceRoutes {
	host := service.http_host.trim_space()
	if host == '' && service.http_port != 0 && (service.http_port < 1 || service.http_port > 65535) {
		return error('HTTP port must be between 1 and 65535')
	}
	if host != '' && (service.http_port < 1 || service.http_port > 65535) {
		return error('HTTP host requires a port between 1 and 65535')
	}
	if host != '' && !valid_route_host(host) {
		return error('HTTP host is invalid')
	}
	if service.https && host == '' {
		return error('HTTPS requires an HTTP host')
	}
	tcp_routes := parse_port_routes(service.tcp_routes, 'TCP')!
	udp_routes := parse_port_routes(service.udp_routes, 'UDP')!
	return ServiceRoutes{
		uid:        service.uid
		http_host:  host
		http_port:  service.http_port
		https:      service.https && host != ''
		tcp:        tcp_routes
		udp:        udp_routes
		onion_host: service.onion_host.trim_space()
	}
}

fn valid_route_host(host string) bool {
	if host.len > 253 || host.starts_with('.') || host.ends_with('.') || host.contains('..') {
		return false
	}
	for label in host.split('.') {
		if label == '' || label.len > 63 || label.starts_with('-') || label.ends_with('-') {
			return false
		}
		for ch in label {
			if !(ch.is_alnum() || ch == `-`) {
				return false
			}
		}
	}
	return true
}

// parse_port_routes parses entrypoint:port lines for TCP or UDP routes.
pub fn parse_port_routes(text string, kind string) ![]PortRoute {
	mut routes := []PortRoute{}
	mut seen := map[string]bool{}
	for raw_line in text.split_into_lines() {
		line := raw_line.trim_space()
		if line == '' || line.starts_with('#') {
			continue
		}
		parts := line.split(':')
		if parts.len != 2 {
			return error('invalid ${kind} route "${line}": expected entrypoint:port')
		}
		entrypoint := parts[0].trim_space()
		port_text := parts[1].trim_space()
		port := port_text.int()
		if !valid_entrypoint(entrypoint) || port_text != port.str() || port < 1 || port > 65535 {
			return error('invalid ${kind} route "${line}": expected entrypoint:port')
		}
		if seen[entrypoint] {
			return error('duplicate ${kind} route entrypoint ${entrypoint}')
		}
		seen[entrypoint] = true
		routes << PortRoute{
			entrypoint: entrypoint
			port:       port
		}
	}
	return routes
}

fn valid_entrypoint(value string) bool {
	if value == '' || value.len > 64 {
		return false
	}
	for ch in value {
		if !(ch.is_alnum() || ch == `_` || ch == `-`) {
			return false
		}
	}
	return true
}

// transform edits a Compose document before it reaches nerdctl.
// Every service joins its app network.
// A routed or Tor-enabled service also joins the Traefik network.
// A rolling service additionally gets a candidate container name.
pub fn (m Manager) transform(compose string, app db.App, service db.Service, deployment db.Deployment) !string {
	rolling_active := service.rolling && m.enabled
	if rolling_active && (m.dynamic_dir.trim_space() == '' || m.network.trim_space() == '') {
		return error('rolling Traefik deployments require a dynamic config directory and external network')
	}
	mut source := compose
	if source.trim_space() == '' {
		if rolling_active {
			return error('rolling service requires routing configured in Settings')
		}
		source = 'services:\n  ${yaml_string(service.name)}:\n    image: ${yaml_string(service.image)}\n'
	}
	doc := yaml.parse_text(source)!
	mut root := object(doc.root, 'Compose document')!.clone()
	mut services := object(root['services'] or { return error('Compose document has no services') },
		'Compose services')!.clone()
	mut service_config := object(services[service.name] or {
		return error('Compose document has no service named ${service.name}')
	}, 'Compose service ${service.name}')!.clone()
	mut labels := map[string]yaml.Any{}
	mut routed_active := false
	tor_active := m.enabled && service.tor_enabled
	if m.enabled {
		routes := parse_service_routes(service)!
		routed_active = routes.http_host != '' || routes.tcp.len > 0 || routes.udp.len > 0
		if rolling_active && !routed_active {
			return error('rolling service requires routing configured in Settings')
		}
		if routed_active && routes.https && !deployment.acme_enabled {
			return error('HTTPS requires a LetsEncrypt email set on the Server page')
		}
		if routed_active || tor_active {
			labels = compose_labels(service_config['labels'] or {
				yaml.Any(map[string]yaml.Any{})
			})!.clone()
		}
	}
	app_network_key := 'cairn_app_${app.uid}'
	proxy_network_key := 'cairn_proxy_${service.uid}'
	if routed_active {
		ports := service_config['ports'] or { yaml.null }
		if ports !is yaml.Null && ports.array().len > 0 {
			return error('routed Traefik services cannot publish host ports; use Compose expose')
		}
		if scalar(service_config['network_mode'] or { yaml.null }) != '' {
			return error('routed Traefik services cannot set network_mode')
		}
	}
	mut app_network := map[string]yaml.Any{}
	app_network['external'] = yaml.Any(true)
	app_network['name'] = yaml.Any('cairn-app-${app.uid}')
	mut proxy_network := map[string]yaml.Any{}
	proxy_network['external'] = yaml.Any(true)
	proxy_network['name'] = yaml.Any(m.network)
	mut networks := object(root['networks'] or { yaml.Any(map[string]yaml.Any{}) },
		'Compose networks')!.clone()
	stabilize_volumes(mut root, app.uid)!
	networks[app_network_key] = yaml.Any(app_network)
	if routed_active || tor_active {
		networks[proxy_network_key] = yaml.Any(proxy_network)
	}
	for service_name, raw_config in services {
		mut config := object(raw_config, 'Compose service ${service_name}')!.clone()
		mut service_networks := compose_networks(config['networks'] or {
			yaml.Any(map[string]yaml.Any{})
		})!.clone()
		service_networks[app_network_key] = yaml.null
		if service_name == service.name && (routed_active || tor_active) {
			service_networks[proxy_network_key] = yaml.null
			if rolling_active {
				config['container_name'] = yaml.Any(candidate_name(service, deployment))
				labels['io.cairn.deployment'] = yaml.Any(deployment.uid)
			}
			labels['io.cairn.service'] = yaml.Any(service.uid)
			labels['traefik.enable'] = yaml.Any('true')
			labels['traefik.docker.network'] = yaml.Any(m.network)
			config['labels'] = yaml.Any(labels)
		}
		config['networks'] = yaml.Any(service_networks)
		// Cairn owns env vars via the Environment editor.
		// Strip any env_file from Compose so a missing or relative reference can never fail the deploy.
		config.delete('env_file')
		if app.env.trim_space() != '' && m.data_dir != '' && app.uid.trim_space() != '' {
			config = with_env_file(config,
				os.join_path(m.data_dir, 'apps', app.uid, '.env'))
		}
		services[service_name] = yaml.Any(config)
	}
	root['services'] = yaml.Any(services)
	root['networks'] = yaml.Any(networks)
	return yaml.Any(root).to_yaml()
}

// routes returns the configured Traefik routes for a service.
// An error is returned for a rolling service with no routing configured.
pub fn (m Manager) routes(service db.Service) !ServiceRoutes {
	if !m.enabled {
		return ServiceRoutes{
			uid: service.uid
		}
	}
	routes := parse_service_routes(service)!
	if service.rolling && routes.http_host == '' && routes.tcp.len == 0 && routes.udp.len == 0
		&& routes.onion_host == '' {
		return error('rolling service requires routing configured in Settings')
	}
	return routes
}

// publish atomically replaces the dynamic config file for one service.
pub fn (m Manager) publish(routes ServiceRoutes, backend string) ! {
	if m.dynamic_dir == '' {
		return error('Traefik dynamic config directory is not configured')
	}
	os.mkdir_all(m.dynamic_dir, mode: 0o755)!
	router_id := 'cairn-${routes.uid}'
	mut root := map[string]yaml.Any{}
	if routes.http_host != '' || routes.onion_host != '' {
		mut servers := []yaml.Any{}
		servers << yaml.Any({
			'url': yaml.Any('http://${backend}:${routes.http_port}')
		})
		mut load_balancer := map[string]yaml.Any{}
		load_balancer['servers'] = yaml.Any(servers)
		mut backend_config := map[string]yaml.Any{}
		backend_config['loadBalancer'] = yaml.Any(load_balancer)
		mut routers := map[string]yaml.Any{}
		mut middlewares := map[string]yaml.Any{}
		if routes.http_host != '' {
			mut router := map[string]yaml.Any{}
			router['rule'] = yaml.Any('Host(`${routes.http_host}`)')
			router['service'] = yaml.Any(router_id)
			router['entryPoints'] = yaml.Any([yaml.Any('web')])
			if routes.https && m.acme_enabled {
				// HTTPS is enabled, so plain HTTP redirects instead of serving.
				redirect_id := '${router_id}-redirect'
				router['middlewares'] = yaml.Any([yaml.Any(redirect_id)])
				middlewares[redirect_id] = yaml.Any({
					'redirectScheme': yaml.Any({
						'scheme':    yaml.Any('https')
						'permanent': yaml.Any(true)
					})
				})
				mut secure_router := map[string]yaml.Any{}
				secure_router['rule'] = yaml.Any('Host(`${routes.http_host}`)')
				secure_router['service'] = yaml.Any(router_id)
				secure_router['entryPoints'] = yaml.Any([yaml.Any('websecure')])
				secure_router['tls'] = yaml.Any({
					'certResolver': yaml.Any('letsencrypt')
				})
				routers['${router_id}-secure'] = yaml.Any(secure_router)
			}
			routers[router_id] = yaml.Any(router)
		}
		if routes.onion_host != '' {
			mut onion_router := map[string]yaml.Any{}
			onion_router['rule'] = yaml.Any('Host(`${routes.onion_host}`)')
			onion_router['service'] = yaml.Any(router_id)
			onion_router['entryPoints'] = yaml.Any([yaml.Any('web')])
			routers['${router_id}-onion'] = yaml.Any(onion_router)
		}
		mut services := map[string]yaml.Any{}
		services[router_id] = yaml.Any(backend_config)
		mut http_config := map[string]yaml.Any{}
		http_config['routers'] = yaml.Any(routers)
		http_config['services'] = yaml.Any(services)
		if middlewares.len > 0 {
			http_config['middlewares'] = yaml.Any(middlewares)
		}
		root['http'] = yaml.Any(http_config)
	}
	if routes.tcp.len > 0 {
		mut routers := map[string]yaml.Any{}
		mut services := map[string]yaml.Any{}
		for i, route in routes.tcp {
			id := '${router_id}-tcp-${i}'
			mut router := map[string]yaml.Any{}
			router['entryPoints'] = yaml.Any([yaml.Any(route.entrypoint)])
			router['rule'] = yaml.Any('HostSNI(`*`)')
			router['service'] = yaml.Any(id)
			routers[id] = yaml.Any(router)
			mut load_balancer := map[string]yaml.Any{}
			load_balancer['servers'] = yaml.Any([yaml.Any({
				'address': yaml.Any('${backend}:${route.port}')
			})])
			mut backend_config := map[string]yaml.Any{}
			backend_config['loadBalancer'] = yaml.Any(load_balancer)
			services[id] = yaml.Any(backend_config)
		}
		mut tcp_config := map[string]yaml.Any{}
		tcp_config['routers'] = yaml.Any(routers)
		tcp_config['services'] = yaml.Any(services)
		root['tcp'] = yaml.Any(tcp_config)
	}
	if routes.udp.len > 0 {
		mut routers := map[string]yaml.Any{}
		mut services := map[string]yaml.Any{}
		for i, route in routes.udp {
			id := '${router_id}-udp-${i}'
			mut router := map[string]yaml.Any{}
			router['entryPoints'] = yaml.Any([yaml.Any(route.entrypoint)])
			router['service'] = yaml.Any(id)
			routers[id] = yaml.Any(router)
			mut load_balancer := map[string]yaml.Any{}
			load_balancer['servers'] = yaml.Any([yaml.Any({
				'address': yaml.Any('${backend}:${route.port}')
			})])
			mut backend_config := map[string]yaml.Any{}
			backend_config['loadBalancer'] = yaml.Any(load_balancer)
			services[id] = yaml.Any(backend_config)
		}
		mut udp_config := map[string]yaml.Any{}
		udp_config['routers'] = yaml.Any(routers)
		udp_config['services'] = yaml.Any(services)
		root['udp'] = yaml.Any(udp_config)
	}
	content := yaml.Any(root).to_yaml()
	path := os.join_path(m.dynamic_dir, '${router_id}.yaml')
	// Skip identical rewrites: Traefik reloads on every file change.
	if os.exists(path) && (os.read_file(path) or { '' }) == content {
		return
	}
	tmp_path := '${path}.new-${os.getpid()}'
	defer {
		os.rm(tmp_path) or {}
	}
	os.write_file(tmp_path, content)!
	os.chmod(tmp_path, 0o644)!
	os.rename(tmp_path, path)!
}

// unpublish removes the dynamic config file for one service.
pub fn (m Manager) unpublish(service_uid string) ! {
	if m.dynamic_dir == '' {
		return error('Traefik dynamic config directory is not configured')
	}
	path := os.join_path(m.dynamic_dir, 'cairn-${service_uid}.yaml')
	if os.exists(path) {
		os.rm(path)!
	}
}

pub fn candidate_name(service db.Service, deployment db.Deployment) string {
	return 'cairn-${service.uid}-${deployment.uid}'
}

fn compose_labels(value yaml.Any) !map[string]yaml.Any {
	return match value {
		map[string]yaml.Any {
			value
		}
		[]yaml.Any {
			mut labels := map[string]yaml.Any{}
			for item in value {
				text := scalar(item)
				key := text.all_before('=')
				if key == text {
					labels[key] = yaml.Any('true')
				} else {
					labels[key] = yaml.Any(text.all_after('='))
				}
			}
			labels
		}
		yaml.Null {
			map[string]yaml.Any{}
		}
		else {
			return error('Compose labels must be a mapping or sequence')
		}
	}
}

fn with_env_file(config map[string]yaml.Any, path string) map[string]yaml.Any {
	mut result := config.clone()
	raw := result['env_file'] or { yaml.null }
	if raw is yaml.Null {
		result['env_file'] = yaml.Any([yaml.Any(path)])
		return result
	}
	mut entries := env_file_entries(raw) or {
		result['env_file'] = yaml.Any([yaml.Any(path)])
		return result
	}
	entries = entries.clone()
	mut found := false
	for entry in entries {
		if env_file_path(entry) == path {
			found = true
			break
		}
	}
	if !found {
		entries << yaml.Any(path)
	}
	result['env_file'] = yaml.Any(entries)
	return result
}

fn env_file_entries(raw yaml.Any) ![]yaml.Any {
	return match raw {
		string { [yaml.Any(raw)] }
		[]yaml.Any { raw }
		map[string]yaml.Any { [yaml.Any(raw)] }
		else { return error('env_file must be a string, mapping, or list') }
	}
}

fn env_file_path(entry yaml.Any) string {
	if entry is string {
		return entry
	}
	if entry is map[string]yaml.Any {
		return scalar(entry['path'] or { yaml.null })
	}
	return ''
}

fn compose_networks(value yaml.Any) !map[string]yaml.Any {
	return match value {
		map[string]yaml.Any {
			value
		}
		[]yaml.Any {
			mut networks := map[string]yaml.Any{}
			for item in value {
				networks[scalar(item)] = yaml.null
			}
			networks
		}
		yaml.Null {
			map[string]yaml.Any{}
		}
		else {
			return error('Compose service networks must be a mapping or sequence')
		}
	}
}

fn stabilize_volumes(mut root map[string]yaml.Any, app_uid string) ! {
	mut volumes := object(root['volumes'] or { yaml.Any(map[string]yaml.Any{}) },
		'Compose volumes')!.clone()
	for name, raw_definition in volumes {
		mut definition := map[string]yaml.Any{}
		match raw_definition {
			map[string]yaml.Any {
				for key, value in raw_definition {
					definition[key] = value
				}
			}
			yaml.Null {
			}
			else {
				return error('Compose volume ${name} must be a mapping')
			}
		}
		external := scalar(yaml.Any(definition).value('external')).to_lower() in [
			'true',
			'1',
			'yes',
		]
		explicit_name := scalar(yaml.Any(definition).value('name'))
		if external || explicit_name != '' {
			continue
		}
		definition['name'] = yaml.Any('cairn-app-${app_uid}-${name}')
		volumes[name] = yaml.Any(definition)
	}
	root['volumes'] = yaml.Any(volumes)
}

fn object(value yaml.Any, name string) !map[string]yaml.Any {
	return match value {
		map[string]yaml.Any { value }
		else { error('${name} must be a mapping') }
	}
}

fn scalar(value yaml.Any) string {
	return match value {
		string { value }
		bool { value.str() }
		int { value.str() }
		i64 { value.str() }
		f64 { value.str() }
		u64 { value.str() }
		else { '' }
	}
}

fn yaml_string(value string) string {
	return json2.encode(json2.Any(value))
}
