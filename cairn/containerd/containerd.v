module containerd

import db
import os
import proxy
import shell
import time
import x.json2
import yaml

const ready_timeout_seconds = 120
// nerdctl may not report health status where systemd is unavailable, so fall back to running after this grace.
const health_status_grace_seconds = 3

pub struct Client {
pub:
	nerdctl_bin       string
	socket            string
	data_dir          string
	proxy_enabled     bool
	proxy_dynamic_dir string
	proxy_network     string
}

pub struct Container {
pub:
	id     string
	name   string
	image  string
	status string
}

pub struct ContainerStats {
pub:
	id          string
	name        string
	cpu_percent string
	mem_usage   string
	mem_percent string
}

pub struct ContainerNetwork {
pub:
	name       string
	rx_bytes   u64
	tx_bytes   u64
	hostshared bool
}

pub struct InterfaceCounters {
pub:
	name     string
	rx_bytes u64
	tx_bytes u64
}

pub fn new(nerdctl_bin string, socket string, data_dir string, proxy_enabled bool, proxy_dynamic_dir string, proxy_network string) Client {
	return Client{
		nerdctl_bin:       nerdctl_bin
		socket:            socket
		data_dir:          data_dir
		proxy_enabled:     proxy_enabled
		proxy_dynamic_dir: proxy_dynamic_dir
		proxy_network:     proxy_network
	}
}

// version returns the nerdctl client and server versions.
pub fn (c Client) version() !string {
	result := shell.run(.nerdctl_version, [c.nerdctl_bin, c.socket])!
	if result.exit_code != 0 {
		return error('nerdctl version failed: ${result.stderr.trim_space()}')
	}
	return result.stdout.trim_space()
}

// containers returns the running containers known to containerd.
pub fn (c Client) containers() ![]Container {
	result := shell.run(.nerdctl_ps, [c.nerdctl_bin, c.socket])!
	if result.exit_code != 0 {
		return error('nerdctl ps failed: ${result.stderr.trim_space()}')
	}
	return parse_ps_output(result.stdout)
}

// containers_all returns every container, including stopped ones.
pub fn (c Client) containers_all() ![]Container {
	result := shell.run(.nerdctl_ps_all, [c.nerdctl_bin, c.socket])!
	if result.exit_code != 0 {
		return error('nerdctl ps -a failed: ${result.stderr.trim_space()}')
	}
	return parse_ps_output(result.stdout)
}

fn parse_ps_output(output string) ![]Container {
	mut containers := []Container{}
	for line in output.split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		parts := line.split('|')
		if parts.len != 4 {
			return error('unexpected nerdctl ps output: ${line}')
		}
		containers << Container{
			id:     parts[0]
			name:   parts[1]
			image:  parts[2]
			status: parts[3]
		}
	}
	return containers
}

// container_stats returns one-shot resource usage for running containers.
pub fn (c Client) container_stats() ![]ContainerStats {
	result := shell.run(.nerdctl_stats, [c.nerdctl_bin, c.socket])!
	if result.exit_code != 0 {
		return error('nerdctl stats failed: ${result.stderr.trim_space()}')
	}
	return parse_container_stats(result.stdout)
}

// container_network_counters sums network counters per running container.
// PIDs resolve in one batched inspect; per-container inspect is only a fallback
// when the batch yields nothing at all.
pub fn (c Client) container_network_counters() ![]ContainerNetwork {
	containers := c.containers()!
	mut names := []string{cap: containers.len}
	for container in containers {
		names << container.name.trim_left('/')
	}
	mut pid_by_name := c.container_pids(names)
	hostshared_by_name := c.hostshared_by_name(names)
	mut result := []ContainerNetwork{cap: containers.len}
	for container in containers {
		name := container.name.trim_left('/')
		mut pid := pid_by_name[name] or { 0 }
		if pid <= 0 && pid_by_name.len == 0 {
			pid = c.container_pid(name) or { 0 }
		}
		if pid <= 0 {
			continue
		}
		content := os.read_file('/proc/${pid}/net/dev') or { continue }
		mut rx := u64(0)
		mut tx := u64(0)
		for iface in parse_net_dev(content, false) {
			rx += iface.rx_bytes
			tx += iface.tx_bytes
		}
		result << ContainerNetwork{
			name:       name
			rx_bytes:   rx
			tx_bytes:   tx
			hostshared: hostshared_by_name[name] or { false }
		}
	}
	return result
}

// container_pids resolves many container PIDs in one inspect call.
// Names that cannot be read are simply absent from the result.
pub fn (c Client) container_pids(names []string) map[string]int {
	if names.len == 0 {
		return map[string]int{}
	}
	mut args := [c.nerdctl_bin, c.socket]
	args << names
	result := shell.run(.nerdctl_pids, args) or { return map[string]int{} }
	if result.exit_code != 0 {
		return map[string]int{}
	}
	return parse_pid_lines(result.stdout)
}

// parse_pid_lines parses name|pid lines from a batched inspect call.
fn parse_pid_lines(output string) map[string]int {
	mut pids := map[string]int{}
	for line in output.split_into_lines() {
		parts := line.trim_space().split('|')
		if parts.len != 2 {
			continue
		}
		name := parts[0].trim_space().trim_left('/')
		pid_text := parts[1].trim_space()
		pid := pid_text.int()
		if name == '' || pid <= 0 || pid_text != pid.str() {
			continue
		}
		pids[name] = pid
	}
	return pids
}

// hostshared_by_name reports whether each container shares the host network namespace.
// Host-networked containers all expose the same /proc net counters.
fn (c Client) hostshared_by_name(names []string) map[string]bool {
	if names.len == 0 {
		return map[string]bool{}
	}
	mut args := [c.nerdctl_bin, c.socket]
	args << names
	result := shell.run(.nerdctl_inspect_all, args) or { return map[string]bool{} }
	if result.exit_code != 0 {
		return map[string]bool{}
	}
	return parse_hostshared(result.stdout)
}

// parse_hostshared reads HostConfig.NetworkMode values from inspect JSON.
fn parse_hostshared(output string) map[string]bool {
	document := json2.decode[json2.Any](output, json2.DecoderOptions{}) or { return map[string]bool{} }
	mut items := []json2.Any{}
	if document is []json2.Any {
		for item in document {
			items << item
		}
	} else {
		items = [document]
	}
	mut shared := map[string]bool{}
	for item in items {
		obj := item.as_map()
		name := (obj['Name'] or { json2.Any('') }).str().trim_left('/')
		if name == '' {
			continue
		}
		host_config := (obj['HostConfig'] or { json2.null }).as_map()
		mode := (host_config['NetworkMode'] or { json2.Any('') }).str()
		shared[name] = mode == 'host' || mode.starts_with('container:')
	}
	return shared
}

fn (c Client) container_pid(name string) !int {
	result := shell.run(.nerdctl_pid, [c.nerdctl_bin, c.socket, name])!
	if result.exit_code != 0 {
		return error('nerdctl inspect pid failed for ${name}: ${result.stderr.trim_space()}')
	}
	pid_text := result.stdout.trim_space()
	pid := pid_text.int()
	if pid_text != pid.str() {
		return error('nerdctl inspect pid returned invalid pid for ${name}: ${pid_text}')
	}
	return pid
}

// system_interface_counters returns counters for physical host interfaces.
pub fn (c Client) system_interface_counters() ![]InterfaceCounters {
	content := os.read_file('/proc/net/dev')!
	return parse_net_dev(content, true)
}

fn parse_net_dev(content string, physical_only bool) []InterfaceCounters {
	mut interfaces := []InterfaceCounters{}
	for line in content.split_into_lines() {
		if !line.contains(':') {
			continue
		}
		parts := line.split(':')
		if parts.len < 2 {
			continue
		}
		name := parts[0].trim_space()
		if name == '' || name == 'lo' {
			continue
		}
		if physical_only && !is_physical_interface(name) {
			continue
		}
		fields := parts[1].split(' ').filter(it != '')
		if fields.len < 9 {
			continue
		}
		interfaces << InterfaceCounters{
			name:     name
			rx_bytes: fields[0].u64()
			tx_bytes: fields[8].u64()
		}
	}
	return interfaces
}

fn is_physical_interface(name string) bool {
	if name.starts_with('veth') || name.starts_with('br-') || name.starts_with('docker') {
		return false
	}
	for prefix in ['eth', 'en', 'wlan', 'wl', 'ww'] {
		if name.starts_with(prefix) {
			return true
		}
	}
	return false
}

fn parse_container_stats(output string) []ContainerStats {
	mut stats := []ContainerStats{}
	for line in output.split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		parts := line.split('|')
		if parts.len != 5 {
			continue
		}
		stats << ContainerStats{
			id:          parts[0].trim_space()
			name:        parts[1].trim_space()
			cpu_percent: parts[2].trim_space()
			mem_usage:   parts[3].trim_space()
			mem_percent: parts[4].trim_space()
		}
	}
	return stats
}

// deploy runs the transformed Compose file with an image override for the selected service.
pub fn (c Client) deploy(compose string, service db.Service, deployment db.Deployment) ! {
	c.deploy_internal(compose, service, deployment, false)!
}

// update pulls the latest image first, then force-recreates the service on it.
// Pulling before touching anything keeps the running container serving on failure.
pub fn (c Client) update(compose string, service db.Service, deployment db.Deployment) ! {
	image := deployment.image.trim_space()
	if image == '' {
		return error('service ${service.name} has no image to pull')
	}
	c.ensure_registry_auth()!
	result := shell.run(.nerdctl_pull, [c.nerdctl_bin, c.socket, image])!
	if result.exit_code != 0 {
		return error('nerdctl pull failed for ${image}: ${result.stderr.trim_space()}')
	}
	c.deploy_internal(compose, service, deployment, true)!
}

fn (c Client) deploy_internal(compose string, service db.Service, deployment db.Deployment, force_recreate bool) ! {
	candidate_deploy := c.proxy_enabled && service.rolling
	mut manager := proxy.new(c.proxy_dynamic_dir, c.proxy_network, c.proxy_enabled)
	manager.acme_enabled = deployment.acme_enabled
	mut routes := proxy.ServiceRoutes{}
	mut old_ids := []string{}
	first_app_deploy := c.ensure_network('cairn-app-${service.app_uid}', true)!
	if candidate_deploy {
		routes = manager.routes(service)!
		c.ensure_network(c.proxy_network, false)!
		old_ids = c.service_container_ids(service.uid)!
	} else if c.proxy_enabled {
		routes = manager.routes(service)!
		if routes.http_host != '' || routes.tcp.len > 0 || routes.udp.len > 0
			|| routes.onion_host != '' {
			c.ensure_network(c.proxy_network, false)!
		}
	}
	routed := routes.http_host != '' || routes.tcp.len > 0 || routes.udp.len > 0
		|| routes.onion_host != ''
	mut deploy_source := compose
	if candidate_deploy && !first_app_deploy {
		deploy_source = prune_to_service(compose, service.name)!
	}
	compose_path, override_path := c.write_compose_files(deploy_source, service, deployment)!
	defer {
		os.rm(override_path) or {}
	}
	project_name := if candidate_deploy {
		'cairn-${service.app_uid}-${deployment.uid}'
	} else {
		'cairn-${service.app_uid}'
	}
	mut compose_args := [c.nerdctl_bin, c.socket, project_name, compose_path, override_path,
		service.name]
	if force_recreate {
		compose_args << 'force-recreate'
	}
	c.ensure_registry_auth()!
	mut result := shell.run(.nerdctl_compose_up, compose_args)!
	mut attempt := 0
	for result.exit_code != 0 && attempt < 3 && is_transient_deploy_error(result.stderr) {
		attempt++
		time.sleep(time.second * attempt)
		result = shell.run(.nerdctl_compose_up, compose_args)!
	}
	if result.exit_code != 0 {
		if candidate_deploy {
			shell.run(.nerdctl_rm, [c.nerdctl_bin, c.socket, proxy.candidate_name(service,
				deployment)]) or {}
		}
		return error('nerdctl compose up failed: ${result.stderr.trim_space()}')
	}
	if !candidate_deploy {
		c.verify_service_running(service, project_name)!
		if routed {
			backend := c.service_proxy_ip(service)!
			manager.publish(routes, backend)!
		}
	}
	if candidate_deploy {
		candidate := proxy.candidate_name(service, deployment)
		backend := c.wait_ready(candidate) or {
			shell.run(.nerdctl_rm, [c.nerdctl_bin, c.socket, candidate]) or {}
			return err
		}
		manager.publish(routes, backend) or {
			shell.run(.nerdctl_rm, [c.nerdctl_bin, c.socket, candidate]) or {}
			return err
		}
		time.sleep(2 * time.second)
		if old_ids.len > 0 {
			mut args := [c.nerdctl_bin, c.socket]
			args << old_ids
			remove := shell.run(.nerdctl_rm, args) or {
				eprintln('cairn app updater: new route is active but old containers could not be retired: ${err}')
				return
			}
			if remove.exit_code != 0 {
				eprintln('cairn app updater: new route is active but old containers could not be retired: ${remove.stderr.trim_space()}')
			}
		}
	}
}

// stop stops one service.
// A rolling service unpublishes its routes and removes its candidate containers.
// A routed non-rolling service unpublishes its routes before the compose stop.
pub fn (c Client) stop(compose string, service db.Service, deployment db.Deployment) ! {
	manager := proxy.new(c.proxy_dynamic_dir, c.proxy_network, c.proxy_enabled)
	if c.proxy_enabled && service.rolling {
		manager.unpublish(service.uid)!
		ids := c.service_container_ids(service.uid)!
		if ids.len > 0 {
			mut args := [c.nerdctl_bin, c.socket]
			args << ids
			remove := shell.run(.nerdctl_rm, args)!
			if remove.exit_code != 0 {
				return error('nerdctl rm failed: ${remove.stderr.trim_space()}')
			}
		}
		return
	}
	if c.proxy_enabled {
		manager.unpublish(service.uid)!
	}
	compose_path := os.join_path(c.data_dir, 'apps', service.app_uid, 'compose.yaml')
	if !os.exists(compose_path) {
		return
	}
	result := shell.run(.nerdctl_compose_stop, [
		c.nerdctl_bin,
		c.socket,
		'cairn-${service.app_uid}',
		compose_path,
		service.name,
	])!
	if result.exit_code != 0 {
		return error('nerdctl compose stop failed: ${result.stderr.trim_space()}')
	}
}

// restart restarts one service.
// A rolling service restarts by deploying a fresh candidate and cutting over to it.
// A routed non-rolling service restarts by redeploying so its routes are published with the current backend address.
pub fn (c Client) restart(compose string, service db.Service, deployment db.Deployment) ! {
	if c.proxy_enabled && service.rolling {
		c.deploy(compose, service, deployment)!
		return
	}
	if c.proxy_enabled {
		manager := proxy.new(c.proxy_dynamic_dir, c.proxy_network, c.proxy_enabled)
		routes := manager.routes(service)!
		if routes.http_host != '' || routes.tcp.len > 0 || routes.udp.len > 0 {
			c.deploy(compose, service, deployment)!
			return
		}
	}
	c.ensure_network('cairn-app-${service.app_uid}', true)!
	compose_path, override_path := c.write_compose_files(compose, service, deployment)!
	defer {
		os.rm(override_path) or {}
	}
	result := shell.run(.nerdctl_compose_restart, [
		c.nerdctl_bin,
		c.socket,
		'cairn-${service.app_uid}',
		compose_path,
		override_path,
		service.name,
	])!
	if result.exit_code != 0 {
		return error('nerdctl compose restart failed: ${result.stderr.trim_space()}')
	}
}

// prune_to_service keeps one service and drops its depends_on.
// Candidate deploys use it when the app was already deployed once.
// The remaining services keep running from their own Compose project.
fn prune_to_service(compose string, service_name string) !string {
	doc := yaml.parse_text(compose)!
	mut root := yaml_object(doc.root, 'Compose document')!.clone()
	mut services := yaml_object(root['services'] or { return error('Compose document has no services') },
		'Compose services')!.clone()
	mut candidate := yaml_object(services[service_name] or {
		return error('Compose document has no service named ${service_name}')
	}, 'Compose service ${service_name}')!.clone()
	candidate.delete('depends_on')
	mut pruned := map[string]yaml.Any{}
	pruned[service_name] = yaml.Any(candidate)
	root['services'] = yaml.Any(pruned)
	return yaml.Any(root).to_yaml()
}

fn yaml_object(value yaml.Any, name string) !map[string]yaml.Any {
	return match value {
		map[string]yaml.Any { value }
		else { error('${name} must be a mapping') }
	}
}

fn (c Client) write_compose_files(compose string, service db.Service, deployment db.Deployment) !(string, string) {
	app_dir := os.join_path(c.data_dir, 'apps', service.app_uid)
	os.mkdir_all(app_dir, mode: 0o700)!
	os.chmod(app_dir, 0o700)!
	compose_path := os.join_path(app_dir, 'compose.yaml')
	staged_compose_path := '${compose_path}.new-${deployment.uid}'
	override_path := os.join_path(app_dir, 'override-${deployment.uid}.yaml')
	source := if compose.trim_space() == '' { 'services: {}\n' } else { compose }
	os.write_file(staged_compose_path, source)!
	os.chmod(staged_compose_path, 0o600)!
	os.rename(staged_compose_path, compose_path)!
	override := 'services:\n  ${yaml_string(service.name)}:\n    image: ${yaml_string(deployment.image)}\n'
	os.write_file(override_path, override)!
	os.chmod(override_path, 0o600)!
	// Always write the app .env, even when empty.
	// Compose may reference it directly or via the transform injection.
	// A missing file fails the whole compose up.
	env_path := os.join_path(app_dir, '.env')
	os.write_file(env_path, deployment.env)!
	os.chmod(env_path, 0o600)!
	return compose_path, override_path
}

// service_proxy_ip returns the service container address on the Traefik network.
pub fn (c Client) service_proxy_ip(service db.Service) !string {
	ids := c.service_container_ids(service.uid)!
	if ids.len == 0 {
		return error('no container found for service ${service.name}')
	}
	return c.container_proxy_ip(ids[0])
}

// container_proxy_ip returns a container's address on the Traefik network.
pub fn (c Client) container_proxy_ip(name string) !string {
	result := shell.run(.nerdctl_inspect, [c.nerdctl_bin, c.socket, name])!
	if result.exit_code != 0 {
		return error('nerdctl inspect failed for ${name}: ${result.stderr.trim_space()}')
	}
	state := inspect_state(result.stdout)!
	return state.proxy_ip_matching(c.proxy_network, c.network_id(c.proxy_network), name)
}

pub fn (c Client) service_container_ids(service_uid string) ![]string {
	result := shell.run(.nerdctl_service_containers, [c.nerdctl_bin, c.socket, service_uid])!
	if result.exit_code != 0 {
		return error('nerdctl service container lookup failed: ${result.stderr.trim_space()}')
	}
	mut ids := []string{}
	for line in result.stdout.split_into_lines() {
		id := line.trim_space()
		if id != '' {
			ids << id
		}
	}
	return ids
}

// wait_ready blocks until the container is running and, when nerdctl reports health, healthy.
// It returns the container IPv4 address on the proxy network.
// A missing address is retried until the deadline instead of failing on the first poll.
fn (c Client) wait_ready(name string) !string {
	deadline := time.now().add(ready_timeout_seconds * time.second)
	health_deadline := time.now().add(health_status_grace_seconds * time.second)
	network_id := c.network_id(c.proxy_network)
	subnets := c.network_subnets(c.proxy_network)
	mut last := 'container not found'
	for {
		result := shell.run(.nerdctl_inspect, [c.nerdctl_bin, c.socket, name])!
		if result.exit_code == 0 {
			state := inspect_state(result.stdout)!
			match state.status {
				'exited', 'dead' {
					return error('container ${name} exited before becoming ready')
				}
				'running' {
					if state.has_health && state.health == 'unhealthy' {
						return error('container ${name} failed its healthcheck')
					}
					eligible := if state.has_health {
						state.health == 'healthy'
					} else {
						!state.expects_health || time.now() >= health_deadline
					}
					if eligible {
						mut ip := state.proxy_ip_matching(c.proxy_network, network_id, name) or { '' }
						if ip == '' {
							ip = state.proxy_ip_in_subnets(subnets, c.proxy_network, name) or {
								last = '${err} (networks: ${state.network_ips.keys().join(',')})'
								''
							}
						}
						if ip != '' {
							return ip
						}
					}
				}
			}
			if last == 'container not found' || state.status != 'running' {
				last = 'status ${state.status}'
			}
			if state.has_health && state.health != '' && state.health != 'healthy' {
				last = 'status ${state.status}, health ${state.health}'
			}
		} else {
			last = result.stderr.trim_space()
		}
		if time.now() >= deadline {
			return error('container ${name} did not become ready: ${last}')
		}
		time.sleep(time.second)
	}
}

// network_id resolves a network name to its ID on a best-effort basis.
// Inspect output may key networks by ID instead of name.
fn (c Client) network_id(name string) string {
	result := shell.run(.nerdctl_network_inspect, [c.nerdctl_bin, c.socket, name]) or {
		return ''
	}
	if result.exit_code != 0 {
		return ''
	}
	document := json2.decode[json2.Any](result.stdout, json2.DecoderOptions{}) or {
		return ''
	}
	mut target := document
	if document is []json2.Any {
		if document.len > 0 {
			target = document[0]
		}
	}
	return (target.as_map()['Id'] or { json2.Any('') }).str()
}

// network_subnets lists the IPv4 subnets of a network on a best-effort basis.
// It lets readiness matching work when inspect output uses placeholder network keys such as unknown-eth0 instead of names or IDs.
fn (c Client) network_subnets(name string) []string {
	result := shell.run(.nerdctl_network_inspect, [c.nerdctl_bin, c.socket, name]) or {
		return []
	}
	if result.exit_code != 0 {
		return []
	}
	document := json2.decode[json2.Any](result.stdout, json2.DecoderOptions{}) or {
		return []
	}
	return collect_subnets(document, [])
}

fn collect_subnets(value json2.Any, found []string) []string {
	mut result := found.clone()
	if value is map[string]json2.Any {
		for key, item in value {
			if key == 'Subnet' && item is string && item != '' {
				result << item
			} else {
				result = collect_subnets(item, result)
			}
		}
		return result
	}
	if value is []json2.Any {
		for item in value {
			result = collect_subnets(item, result)
		}
	}
	return result
}

pub fn (c Client) ensure_network(name string, create bool) !bool {
	result := shell.run(.nerdctl_network_inspect, [c.nerdctl_bin, c.socket, name])!
	if result.exit_code == 0 {
		return false
	}
	if !create {
		return error('Traefik network ${name} does not exist')
	}
	created := shell.run(.nerdctl_network_create, [c.nerdctl_bin, c.socket, name])!
	if created.exit_code != 0 {
		return error('nerdctl network create failed: ${created.stderr.trim_space()}')
	}
	return true
}

// is_cni_race_error reports the transient firewall chain creation race.
// Concurrent network setup can collide when creating iptables chains.
fn is_cni_race_error(output string) bool {
	return output.contains('cni.Setup') && output.contains('CHAIN_USER_ADD failed')
}

// is_transient_deploy_error reports failures worth retrying during compose up.
// That covers CNI chain races and mid-pull connection resets/timeouts.
fn is_transient_deploy_error(output string) bool {
	if is_cni_race_error(output) {
		return true
	}
	lower := output.to_lower()
	return lower.contains('connection reset by peer') || lower.contains('connection timed out')
		|| lower.contains('i/o timeout') || lower.contains('tls handshake timeout')
		|| lower.contains('failed to do request: get ')
		|| (lower.contains('failed to copy') && lower.contains('httpreadseeker'))
}

// verify_service_running confirms the service container stays up after compose up.
// Compose up --detach exits 0 even when the container starts and immediately exits.
// Without this check a crash-looping service is recorded as a successful deploy.
// On failure, the last log lines are included in the error.
fn (c Client) verify_service_running(service db.Service, project string) ! {
	deadline := time.now().add(5 * time.second)
	mut exited_id := ''
	mut last_status := 'no container created'
	for {
		result := shell.run(.nerdctl_compose_containers, [c.nerdctl_bin, c.socket, project,
			service.name])!
		if result.exit_code != 0 {
			return error('nerdctl ps failed after deploy: ${result.stderr.trim_space()}')
		}
		rows := parse_compose_ps(result.stdout)
		for row in rows {
			if row.status.starts_with('Up') {
				return
			}
			exited_id = row.id
			last_status = row.status
		}
		if rows.len == 0 {
			last_status = 'no container created'
		}
		if time.now() >= deadline {
			break
		}
		time.sleep(500 * time.millisecond)
	}
	mut detail := ''
	if exited_id != '' {
		logs := shell.run(.nerdctl_logs, [c.nerdctl_bin, c.socket, exited_id]) or {
			shell.Result{}
		}
		lines := logs.stdout.trim_space()
		if lines != '' {
			detail = ': ${lines}'
		}
	}
	return error('service ${service.name} is not running after deploy (${last_status})${detail}')
}

fn parse_compose_ps(output string) []Container {
	mut rows := []Container{}
	for line in output.split_into_lines() {
		parts := line.trim_space().split('|')
		if parts.len != 2 {
			continue
		}
		id := parts[0].trim_space()
		if id == '' {
			continue
		}
		rows << Container{
			id:     id
			status: parts[1].trim_space()
		}
	}
	return rows
}

fn yaml_string(value string) string {
	return json2.encode(json2.Any(value))
}

struct ReadyState {
mut:
	status         string
	health         string
	has_health     bool
	expects_health bool
	network_ips    map[string]string
}

fn (s ReadyState) proxy_ip(network string, name string) !string {
	return s.proxy_ip_matching(network, '', name)
}

fn (s ReadyState) proxy_ip_matching(network string, network_id string, name string) !string {
	if network_id != '' {
		ip := s.network_ips[network_id] or { '' }
		if ip != '' {
			return ip
		}
	}
	return s.proxy_ip_by_name(network, name)
}

fn (s ReadyState) proxy_ip_in_subnets(subnets []string, network string, name string) !string {
	for _, ip in s.network_ips {
		for subnet in subnets {
			if ip_in_subnet(ip, subnet) {
				return ip
			}
		}
	}
	return error('container ${name} has no IPv4 address on network ${network}')
}

fn ip_in_subnet(ip string, cidr string) bool {
	parts := cidr.split('/')
	if parts.len != 2 {
		return false
	}
	prefix_text := parts[1].trim_space()
	prefix := prefix_text.int()
	if prefix_text != prefix.str() || prefix < 0 || prefix > 32 {
		return false
	}
	address := parse_ipv4(ip)
	network := parse_ipv4(parts[0].trim_space())
	if address == 0 || network == 0 {
		return false
	}
	if prefix == 0 {
		return true
	}
	mask := u32(0xffffffff) << u32(32 - prefix)
	return address & mask == network & mask
}

fn parse_ipv4(value string) u32 {
	parts := value.trim_space().split('.')
	if parts.len != 4 {
		return 0
	}
	mut result := u32(0)
	for part in parts {
		number := part.int()
		if part != number.str() || number < 0 || number > 255 {
			return 0
		}
		result = (result << 8) | u32(number)
	}
	return result
}

fn (s ReadyState) proxy_ip_by_name(network string, name string) !string {
	ip := s.network_ips[network] or { '' }
	if ip == '' {
		return error('container ${name} has no IPv4 address on network ${network}')
	}
	return ip
}

fn inspect_state(output string) !ReadyState {
	containers := json2.decode[[]json2.Any](output, json2.DecoderOptions{})!
	if containers.len == 0 {
		return error('nerdctl inspect returned no containers')
	}
	container := containers[0].as_map()
	state := (container['State'] or { return error('nerdctl inspect output has no State') }).as_map()
	mut result := ReadyState{
		status:      (state['Status'] or { json2.Any('') }).str()
		network_ips: map[string]string{}
	}
	if health := state['Health'] {
		result.has_health = true
		result.health = (health.as_map()['Status'] or { json2.Any('') }).str()
	}
	config := (container['Config'] or { json2.null }).as_map()
	if healthcheck := config['Healthcheck'] {
		result.expects_health = healthcheck !is json2.Null
	}
	if network_settings := container['NetworkSettings'] {
		networks := (network_settings.as_map()['Networks'] or { json2.null }).as_map()
		for network, endpoint in networks {
			ip := (endpoint.as_map()['IPAddress'] or { json2.Any('') }).str()
			if ip != '' {
				result.network_ips[network] = ip
			}
		}
	}
	return result
}
