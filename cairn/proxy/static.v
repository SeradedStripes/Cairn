module proxy

import db
import os
import yaml

pub struct EntrypointSyncResult {
pub:
	changed  bool
	recreate bool
}

struct DesiredEntrypoint {
	address  string
	listen   string
	protocol string
	port     int
}

// sync_entrypoints adds entrypoints needed by rolling routes to the static config.
// Existing entrypoints keep their configured addresses.
// Missing entrypoints listen on the route target port.
// It also writes the Compose ports override needed to publish those ports.
pub fn sync_entrypoints(static_path string, ports_override_path string, services []db.Service, email string, custom []db.TraefikEntrypoint) !EntrypointSyncResult {
	mut desired := map[string]DesiredEntrypoint{}
	for service in services {
		if !service.rolling {
			continue
		}
		routes := parse_service_routes(service)!
		for route in routes.tcp {
			add_desired_entrypoint(mut desired, route.entrypoint, 'tcp', route.port)!
		}
		for route in routes.udp {
			add_desired_entrypoint(mut desired, route.entrypoint, 'udp', route.port)!
		}
	}
	mut custom_names := map[string]bool{}
	for entrypoint in custom {
		protocol, port := listen_parts(entrypoint.address, entrypoint.name)!
		desired[entrypoint.name] = DesiredEntrypoint{
			address:  entrypoint.address
			listen:   '${protocol}:${port}'
			protocol: protocol
			port:     port
		}
		custom_names[entrypoint.name] = true
	}
	if !os.exists(static_path) {
		if desired.len == 0 {
			return EntrypointSyncResult{}
		}
		return error('Traefik static config not found: ${static_path}')
	}
	content := os.read_file(static_path)!
	doc := yaml.parse_text(content)!
	mut root := object(doc.root, 'Traefik static config')!.clone()
	mut entrypoints := map[string]yaml.Any{}
	raw_entrypoints := root['entryPoints'] or { yaml.null }
	if raw_entrypoints !is yaml.Null {
		entrypoints = object(raw_entrypoints, 'Traefik entryPoints')!.clone()
	}
	mut changed := false
	for name, want in desired {
		existing := entrypoints[name] or { yaml.null }
		if existing !is yaml.Null && custom_names[name] {
			address := entrypoint_address(existing, name)!
			if address != want.address {
				mut entrypoint := map[string]yaml.Any{}
				entrypoint['address'] = yaml.Any(want.address)
				entrypoints[name] = yaml.Any(entrypoint)
				changed = true
			}
			continue
		}
		if existing !is yaml.Null {
			address := entrypoint_address(existing, name)!
			protocol, port := listen_parts(address, name)!
			if protocol != want.protocol {
				return error('Traefik entrypoint ${name} is a ${protocol} entrypoint but a ${want.protocol} route needs it')
			}
			desired[name] = DesiredEntrypoint{
				address:  address
				listen:   want.listen
				protocol: protocol
				port:     port
			}
		} else {
			mut entrypoint := map[string]yaml.Any{}
			entrypoint['address'] = yaml.Any(want.address)
			entrypoints[name] = yaml.Any(entrypoint)
			changed = true
		}
	}
	if apply_entrypoint_defaults(mut entrypoints)! {
		changed = true
	}
	mut existing_resolver := root['certificatesResolvers'] or { yaml.null }
	if email.trim_space() != '' {
		desired_resolver := acme_resolver(email.trim_space())
		if existing_resolver is yaml.Null || !resolver_matches(existing_resolver, email.trim_space()) {
			root['certificatesResolvers'] = desired_resolver
			changed = true
		}
	} else if existing_resolver !is yaml.Null {
		root.delete('certificatesResolvers')
		changed = true
	}
	validate_entrypoint_conflicts(entrypoints, desired)!
	if changed {
		root['entryPoints'] = yaml.Any(entrypoints)
		os.write_file(static_path, yaml.Any(root).to_yaml())!
	}
	ports := desired_ports(desired)
	override := ports_override_content(ports)
	existing_override := os.read_file(ports_override_path) or { '' }
	mut override_changed := false
	if existing_override != override {
		write_file_atomically(ports_override_path, override)!
		override_changed = true
	}
	return EntrypointSyncResult{
		changed:  changed
		recreate: changed || override_changed
	}
}

// static_entrypoint_addresses lists entrypoint addresses in a static config file.
pub fn static_entrypoint_addresses(static_path string) !map[string]string {
	content := os.read_file(static_path)!
	doc := yaml.parse_text(content)!
	root := object(doc.root, 'Traefik static config')!
	raw_entrypoints := root['entryPoints'] or { yaml.null }
	mut addresses := map[string]string{}
	if raw_entrypoints is yaml.Null {
		return addresses
	}
	entrypoints := object(raw_entrypoints, 'Traefik entryPoints')!
	for name, raw in entrypoints {
		addresses[name] = entrypoint_address(raw, name)!
	}
	return addresses
}

// remove_entrypoint deletes one entrypoint from a static config file.
// It reports whether the file changed.
pub fn remove_entrypoint(static_path string, name string) !bool {
	if !os.exists(static_path) {
		return false
	}
	content := os.read_file(static_path)!
	doc := yaml.parse_text(content)!
	mut root := object(doc.root, 'Traefik static config')!.clone()
	raw_entrypoints := root['entryPoints'] or { yaml.null }
	if raw_entrypoints is yaml.Null {
		return false
	}
	mut entrypoints := object(raw_entrypoints, 'Traefik entryPoints')!.clone()
	if entrypoints[name] or { yaml.null } is yaml.Null {
		return false
	}
	entrypoints.delete(name)
	root['entryPoints'] = yaml.Any(entrypoints)
	os.write_file(static_path, yaml.Any(root).to_yaml())!
	return true
}

const entrypoint_grace_timeout = '30s'
const entrypoint_request_accept_grace_timeout = '10s'

// apply_entrypoint_defaults enables socket sharing and graceful shutdown on every entrypoint.
fn apply_entrypoint_defaults(mut entrypoints map[string]yaml.Any) !bool {
	mut changed := false
	for name, raw in entrypoints {
		mut config := map[string]yaml.Any{}
		if raw is string {
			config['address'] = yaml.Any(raw)
			changed = true
		} else {
			config = object(raw, 'Traefik entrypoint ${name}')!.clone()
		}
		if scalar(config['reusePort'] or { yaml.null }) != 'true' {
			config['reusePort'] = yaml.Any(true)
			changed = true
		}
		if apply_entrypoint_http_defaults(mut config)! {
			changed = true
		}
		mut transport_raw := config['transport'] or { yaml.null }
		mut transport := map[string]yaml.Any{}
		if transport_raw !is yaml.Null {
			transport = object(transport_raw, 'Traefik entrypoint ${name} transport')!.clone()
		}
		mut lifecycle_raw := transport['lifeCycle'] or { yaml.null }
		mut lifecycle := map[string]yaml.Any{}
		if lifecycle_raw !is yaml.Null {
			lifecycle = object(lifecycle_raw,
				'Traefik entrypoint ${name} lifeCycle')!.clone()
		}
		if scalar(lifecycle['graceTimeOut'] or { yaml.null }) != entrypoint_grace_timeout {
			lifecycle['graceTimeOut'] = yaml.Any(entrypoint_grace_timeout)
			changed = true
		}
		if scalar(lifecycle['requestAcceptGraceTimeout'] or {
			yaml.null
		}) != entrypoint_request_accept_grace_timeout {
			lifecycle['requestAcceptGraceTimeout'] = yaml.Any(entrypoint_request_accept_grace_timeout)
			changed = true
		}
		transport['lifeCycle'] = yaml.Any(lifecycle)
		config['transport'] = yaml.Any(transport)
		entrypoints[name] = yaml.Any(config)
	}
	return changed
}

// apply_entrypoint_http_defaults hardens header handling on one entrypoint.
fn apply_entrypoint_http_defaults(mut config map[string]yaml.Any) !bool {
	mut changed := false
	mut http_raw := config['http'] or { yaml.null }
	mut http_cfg := map[string]yaml.Any{}
	if http_raw !is yaml.Null {
		http_cfg = object(http_raw, 'Traefik entrypoint http')!.clone()
	}
	if scalar(http_cfg['aliasHeadersStrategy'] or { yaml.null }) != 'delete' {
		http_cfg['aliasHeadersStrategy'] = yaml.Any('delete')
		changed = true
	}
	desired_encoded := {
		'allowEncodedSlash':         true
		'allowEncodedNullCharacter': false
		'allowEncodedBackSlash':     false
		'allowEncodedPercent':       true
		'allowEncodedSemicolon':     false
		'allowEncodedHash':          false
		'allowEncodedQuestionMark':  false
	}
	mut encoded_raw := http_cfg['encodedCharacters'] or { yaml.null }
	mut encoded := map[string]yaml.Any{}
	if encoded_raw !is yaml.Null {
		encoded = object(encoded_raw, 'Traefik entrypoint encodedCharacters')!.clone()
	}
	for key, want in desired_encoded {
		if scalar(encoded[key] or { yaml.null }) != want.str() {
			encoded[key] = yaml.Any(want)
			changed = true
		}
	}
	http_cfg['encodedCharacters'] = yaml.Any(encoded)
	config['http'] = yaml.Any(http_cfg)
	return changed
}

fn resolver_matches(existing yaml.Any, email string) bool {
	return scalar(existing.value('letsencrypt.acme.email')) == email
		&& scalar(existing.value('letsencrypt.acme.storage')) == '/etc/traefik/state/acme.json'
		&& scalar(existing.value('letsencrypt.acme.httpChallenge.entryPoint')) == 'web'
}

fn acme_resolver(email string) yaml.Any {
	mut acme := map[string]yaml.Any{}
	acme['email'] = yaml.Any(email)
	acme['storage'] = yaml.Any('/etc/traefik/state/acme.json')
	acme['httpChallenge'] = yaml.Any({
		'entryPoint': yaml.Any('web')
	})
	return yaml.Any({
		'letsencrypt': yaml.Any({
			'acme': yaml.Any(acme)
		})
	})
}

fn add_desired_entrypoint(mut desired map[string]DesiredEntrypoint, name string, protocol string, port int) ! {
	address := if protocol == 'udp' { ':${port}/udp' } else { ':${port}' }
	existing := desired[name] or { DesiredEntrypoint{} }
	if existing.protocol != '' && existing.protocol != protocol {
		return error('Traefik entrypoint ${name} is used for both TCP and UDP routes')
	}
	desired[name] = DesiredEntrypoint{
		address:  address
		listen:   '${protocol}:${port}'
		protocol: protocol
		port:     port
	}
}

fn entrypoint_address(value yaml.Any, name string) !string {
	if value is string {
		return value
	}
	config := object(value, 'Traefik entrypoint ${name}')!
	address := scalar(config['address'] or { yaml.null })
	if address == '' {
		return error('Traefik entrypoint ${name} has no address')
	}
	return address
}

fn listen_parts(address string, name string) !(string, int) {
	mut rest := address.trim_space()
	mut protocol := 'tcp'
	if rest.ends_with('/udp') {
		protocol = 'udp'
		rest = rest[..rest.len - 4]
	} else if rest.ends_with('/tcp') {
		rest = rest[..rest.len - 4]
	}
	colon := rest.last_index(':') or { -1 }
	if colon < 0 {
		return error('Traefik entrypoint ${name} address is invalid: ${address}')
	}
	port_text := rest[colon + 1..]
	port := port_text.int()
	if port_text != port.str() || port < 1 || port > 65535 {
		return error('Traefik entrypoint ${name} address is invalid: ${address}')
	}
	return protocol, port
}

fn validate_entrypoint_conflicts(entrypoints map[string]yaml.Any, desired map[string]DesiredEntrypoint) ! {
	mut seen := map[string]string{}
	for name, raw in entrypoints {
		address := entrypoint_address(raw, name)!
		protocol, port := listen_parts(address, name)!
		key := '${protocol}:${port}'
		other := seen[key] or { '' }
		if other != '' && other != name {
			return error('Traefik entrypoints ${other} and ${name} both listen on ${key}')
		}
		seen[key] = name
	}
	for name, want in desired {
		if want.port == 0 {
			continue
		}
		key := '${want.protocol}:${want.port}'
		other := seen[key] or { '' }
		if other != '' && other != name {
			return error('Traefik entrypoints ${other} and ${name} both listen on ${key}')
		}
	}
}

fn desired_ports(desired map[string]DesiredEntrypoint) []string {
	mut seen := map[string]bool{}
	mut ports := []string{}
	for name, want in desired {
		if name == 'web' || name == 'websecure' {
			continue
		}
		key := '${want.protocol}:${want.port}'
		if seen[key] {
			continue
		}
		seen[key] = true
		ports << '${want.port}:${want.port}/${want.protocol}'
	}
	ports.sort()
	return ports
}

fn ports_override_content(entries []string) string {
	_ = entries
	mut content := 'services:\n  traefik:\n'
	content += '    volumes:\n'
	content += '      - type: bind\n'
	content += '        source: "\${CAIRN_DATA_DIR}/traefik"\n'
	content += '        target: /etc/traefik/state\n'
	content += '    network_mode: host\n'
	content += '    ports: !reset []\n'
	content += '    networks: !reset []\n'
	return content
}

fn write_file_atomically(path string, content string) ! {
	tmp_path := '${path}.new-${os.getpid()}'
	defer {
		os.rm(tmp_path) or {}
	}
	os.write_file(tmp_path, content)!
	os.chmod(tmp_path, 0o644)!
	os.rename(tmp_path, path)!
}
