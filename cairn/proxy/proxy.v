module proxy

import db
import json2
import os
import yaml

pub struct Manager {
pub:
	dynamic_dir string
	network     string
}

pub struct Route {
pub:
	uid          string
	rule         string
	port         int
	scheme       string
	entrypoints  []string
	middlewares  []string
	tls          bool
	tls_resolver string
}

pub fn new(dynamic_dir string, network string) Manager {
	return Manager{
		dynamic_dir: dynamic_dir
		network:     network
	}
}

// transform edits a rolling service Compose document before it reaches nerdctl.
pub fn (m Manager) transform(compose string, app db.App, service db.Service, deployment db.Deployment) !string {
	if service.rolling && (m.dynamic_dir.trim_space() == '' || m.network.trim_space() == '') {
		return error('rolling Traefik deployments require a dynamic config directory and external network')
	}
	mut source := compose
	if source.trim_space() == '' {
		if service.rolling {
			return error('rolling service requires Compose Traefik router labels')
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
	if service.rolling {
		labels = compose_labels(service_config['labels'] or {
			yaml.Any(map[string]yaml.Any{})
		})!.clone()
		_ := route_from_labels(labels, service_config, service.uid)!
	}
	app_network_key := 'cairn_app_${app.uid}'
	proxy_network_key := 'cairn_proxy_${service.uid}'
	if service.rolling {
		ports := service_config['ports'] or { yaml.null }
		if ports !is yaml.Null && ports.array().len > 0 {
			return error('rolling Traefik services cannot publish host ports; use Compose expose')
		}
		if scalar(service_config['network_mode'] or { yaml.null }) != '' {
			return error('rolling Traefik services cannot set network_mode')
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
	if service.rolling {
		networks[proxy_network_key] = yaml.Any(proxy_network)
	}
	for service_name, raw_config in services {
		mut config := object(raw_config, 'Compose service ${service_name}')!.clone()
		mut service_networks := compose_networks(config['networks'] or {
			yaml.Any(map[string]yaml.Any{})
		})!.clone()
		service_networks[app_network_key] = yaml.null
		if service_name == service.name && service.rolling {
			service_networks[proxy_network_key] = yaml.null
			config['container_name'] = yaml.Any(candidate_name(service, deployment))
			labels['io.cairn.service'] = yaml.Any(service.uid)
			labels['io.cairn.deployment'] = yaml.Any(deployment.uid)
			labels['traefik.enable'] = yaml.Any('true')
			labels['traefik.docker.network'] = yaml.Any(m.network)
			config['labels'] = yaml.Any(labels)
		}
		config['networks'] = yaml.Any(service_networks)
		services[service_name] = yaml.Any(config)
	}
	root['services'] = yaml.Any(services)
	root['networks'] = yaml.Any(networks)
	return yaml.Any(root).to_yaml()
}

pub fn (m Manager) route(compose string, service db.Service) !Route {
	doc := yaml.parse_text(compose)!
	root := object(doc.root, 'Compose document')!
	services := object(root['services'] or { return error('Compose document has no services') },
		'Compose services')!
	service_config := object(services[service.name] or {
		return error('Compose document has no service named ${service.name}')
	}, 'Compose service ${service.name}')!
	labels := compose_labels(service_config['labels'] or { yaml.Any(map[string]yaml.Any{}) })!
	return route_from_labels(labels, service_config, service.uid)
}

pub fn (m Manager) publish(route Route, backend string) ! {
	if m.dynamic_dir == '' {
		return error('Traefik dynamic config directory is not configured')
	}
	os.mkdir_all(m.dynamic_dir, mode: 0o755)!
	router_id := 'cairn-${route.uid}'
	backend_id := 'cairn-${route.uid}'
	mut router := map[string]json2.Any{}
	router['rule'] = json2.Any(route.rule)
	router['service'] = json2.Any(backend_id)
	mut entrypoints := []json2.Any{}
	for entrypoint in route.entrypoints {
		entrypoints << json2.Any(entrypoint)
	}
	router['entryPoints'] = json2.Any(entrypoints)
	if route.middlewares.len > 0 {
		mut middlewares := []json2.Any{}
		for middleware in route.middlewares {
			middlewares << json2.Any(middleware)
		}
		router['middlewares'] = json2.Any(middlewares)
	}
	if route.tls {
		mut tls_config := map[string]json2.Any{}
		if route.tls_resolver != '' {
			tls_config['certResolver'] = json2.Any(route.tls_resolver)
		}
		router['tls'] = json2.Any(tls_config)
	}
	mut servers := []json2.Any{}
	servers << json2.Any({
		'url': json2.Any('${route.scheme}://${backend}:${route.port}')
	})
	mut load_balancer := map[string]json2.Any{}
	load_balancer['servers'] = json2.Any(servers)
	mut backend_config := map[string]json2.Any{}
	backend_config['loadBalancer'] = json2.Any(load_balancer)
	mut routers := map[string]json2.Any{}
	routers[router_id] = json2.Any(router)
	mut services := map[string]json2.Any{}
	services[backend_id] = json2.Any(backend_config)
	mut http_config := map[string]json2.Any{}
	http_config['routers'] = json2.Any(routers)
	http_config['services'] = json2.Any(services)
	content := json2.encode({
		'http': json2.Any(http_config)
	}, json2.EncoderOptions{})
	path := os.join_path(m.dynamic_dir, '${router_id}.json')
	tmp_path := '${path}.new-${os.getpid()}'
	defer {
		os.rm(tmp_path) or {}
	}
	os.write_file(tmp_path, content)!
	os.chmod(tmp_path, 0o644)!
	os.rename(tmp_path, path)!
}

pub fn candidate_name(service db.Service, deployment db.Deployment) string {
	return 'cairn-${service.uid}-${deployment.uid}'
}

fn route_from_labels(labels map[string]yaml.Any, service_config map[string]yaml.Any, service_uid string) !Route {
	mut keys := labels.keys()
	keys.sort()
	mut router_name := ''
	mut rule := ''
	mut router_count := 0
	for key in keys {
		if key.starts_with('traefik.http.routers.') && key.ends_with('.rule') {
			router_count++
			if router_count > 1 {
				return error('rolling service supports one Traefik HTTP router rule')
			}
			router_name = key.all_after('traefik.http.routers.').all_before_last('.rule')
			value := labels[key] or { yaml.null }
			rule = scalar(value)
		}
	}
	if rule == '' {
		return error('rolling service requires a traefik.http.routers.<name>.rule Compose label')
	}
	router_service := scalar(labels['traefik.http.routers.${router_name}.service'] or {
		yaml.Any(router_name)
	})
	mut port := 0
	for key in keys {
		if key == 'traefik.http.services.${router_service}.loadbalancer.server.port' {
			value := labels[key] or { yaml.null }
			port = scalar(value).int()
			if port > 0 {
				break
			}
		}
	}
	if port == 0 {
		port = exposed_port(service_config['expose'] or { yaml.null })
	}
	if port < 1 || port > 65535 {
		return error('rolling service requires a Traefik backend port label or Compose expose port')
	}
	entrypoints := split_labels(scalar(labels['traefik.http.routers.${router_name}.entrypoints'] or {
		yaml.Any('web')
	}))
	middlewares := split_labels(scalar(labels['traefik.http.routers.${router_name}.middlewares'] or {
		yaml.null
	}))
	tls_value := scalar(labels['traefik.http.routers.${router_name}.tls'] or { yaml.null })
	tls_resolver := scalar(labels['traefik.http.routers.${router_name}.tls.certresolver'] or {
		yaml.null
	})
	scheme := scalar(labels['traefik.http.services.${router_service}.loadbalancer.server.scheme'] or {
		yaml.Any('http')
	})
	return Route{
		uid:          service_uid
		rule:         rule
		port:         port
		scheme:       if scheme in ['http', 'https'] { scheme } else { 'http' }
		entrypoints:  entrypoints
		middlewares:  middlewares
		tls:          tls_value.to_lower() in ['true', '1', 'yes'] || tls_resolver != ''
		tls_resolver: tls_resolver
	}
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

fn exposed_port(value yaml.Any) int {
	values := match value {
		[]yaml.Any { value }
		string { [yaml.Any(value)] }
		else { []yaml.Any{} }
	}
	for item in values {
		port_text := scalar(item).all_before('/')
		port := port_text.all_after_last(':').int()
		if port > 0 && port <= 65535 {
			return port
		}
	}
	return 0
}

fn split_labels(value string) []string {
	mut out := []string{}
	for item in value.split(',') {
		clean := item.trim_space()
		if clean != '' {
			out << clean
		}
	}
	return out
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
