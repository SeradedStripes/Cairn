module updater

import os
import shell
import time
import x.json2

pub struct ServerUpdateStatus {
pub:
	status            string
	current_version   string
	available_version string
	message           string
}

pub struct ServerUpdateManager {
pub:
	nerdctl_bin     string
	socket          string
	data_dir        string
	current_version string
	running_version string
	web_port        string
	update_image    string
	traefik_image   string
	pull_policy     string
}

pub fn new_server_update_manager(nerdctl_bin string, socket string, data_dir string, web_port string) ServerUpdateManager {
	return ServerUpdateManager{
		nerdctl_bin:     nerdctl_bin
		socket:          socket
		data_dir:        data_dir
		current_version: cairn_version
		running_version: detect_running_image(nerdctl_bin, socket, 'cairn', cairn_version).version
		web_port:        web_port
		update_image:    env_or('CAIRN_UPDATE_IMAGE', 'ghcr.io/seradedstripes/cairn:latest')
		traefik_image:   env_or('CAIRN_TRAEFIK_IMAGE', 'ghcr.io/seradedstripes/cairn-traefik:latest')
		pull_policy:     env_or('CAIRN_UPDATE_PULL_POLICY', 'always')
	}
}

pub fn (m ServerUpdateManager) status() ServerUpdateStatus {
	current_version := m.status_version()
	path := os.join_path(m.data_dir, 'server-update.state')
	lines := os.read_lines(path) or {
		return ServerUpdateStatus{
			status:          'not_checked'
			current_version: current_version
			message:         'Check for an update when you are ready.'
		}
	}
	if lines.len < 4 {
		return ServerUpdateStatus{
			status:          'failed'
			current_version: current_version
			message:         'The previous update job returned an invalid status.'
		}
	}
	return ServerUpdateStatus{
		status:            lines[0]
		current_version:   current_version
		available_version: lines[2]
		message:           lines[3]
	}
}

pub fn (m ServerUpdateManager) start_check() ! {
	if m.uses_registry_metadata() {
		running := m.running_image()
		running_traefik := m.running_traefik_image()
		m.write_state('checking', running, '', 'Checking the latest published Cairn image.')!
		spawn m.check_registry_metadata(running, running_traefik)
		return
	}
	m.start('check')!
}

pub fn (m ServerUpdateManager) start_update() ! {
	m.start('update')!
}

fn (m ServerUpdateManager) start(action string) ! {
	result := shell.run(.nerdctl_inspect, [m.nerdctl_bin, m.socket, 'cairn'])!
	if result.exit_code != 0 {
		return error('could not inspect the Cairn container: ${result.stderr.trim_space()}')
	}
	containers := json2.decode[[]json2.Any](result.stdout, json2.DecoderOptions{})!
	if containers.len == 0 {
		return error('nerdctl inspect returned no Cairn container')
	}
	config := (containers[0].as_map()['Config'] or { json2.null }).as_map()
	image := (config['Image'] or { json2.Any('') }).str()
	if image == '' {
		return error('could not determine the current Cairn image')
	}
	current_version := image_version(config, m.current_version)
	job_id := time.now().unix_nano().str()
	started := shell.run(.nerdctl_update_start, [
		m.nerdctl_bin,
		m.socket,
		image,
		action,
		current_version,
		m.data_dir,
		m.web_port,
		job_id,
		m.update_image,
		m.pull_policy,
		'/etc/cairn/compose.env',
		m.traefik_image,
	])!
	if started.exit_code != 0 {
		return error('could not start the Cairn update helper: ${started.stderr.trim_space()}')
	}
}

fn (m ServerUpdateManager) status_version() string {
	if m.running_version != '' {
		return m.running_version
	}
	return if m.current_version == '' { cairn_version } else { m.current_version }
}

struct RunningImage {
	version string
	digest  string
}

fn (m ServerUpdateManager) running_image() RunningImage {
	fallback := if m.current_version == '' { cairn_version } else { m.current_version }
	return detect_running_image(m.nerdctl_bin, m.socket, 'cairn', fallback)
}

fn (m ServerUpdateManager) running_traefik_image() RunningImage {
	return detect_running_image(m.nerdctl_bin, m.socket, 'cairn-traefik', '')
}

fn detect_running_image(nerdctl_bin string, socket string, container_name string, fallback string) RunningImage {
	if nerdctl_bin == '' || socket == '' {
		return RunningImage{
			version: fallback
		}
	}
	result := shell.run(.nerdctl_inspect, [nerdctl_bin, socket, container_name]) or {
		return RunningImage{
			version: fallback
		}
	}
	if result.exit_code != 0 {
		return RunningImage{
			version: fallback
		}
	}
	containers := json2.decode[[]json2.Any](result.stdout, json2.DecoderOptions{}) or {
		return RunningImage{
			version: fallback
		}
	}
	if containers.len == 0 {
		return RunningImage{
			version: fallback
		}
	}
	container := containers[0].as_map()
	config := (container['Config'] or { json2.null }).as_map()
	return RunningImage{
		version: image_version(config, fallback)
		digest:  (container['Image'] or { json2.Any('') }).str()
	}
}

fn (m ServerUpdateManager) uses_registry_metadata() bool {
	if m.pull_policy != 'always' {
		return false
	}
	reference := parse_image_reference(m.update_image) or { return false }
	return reference.remote
}

fn (m ServerUpdateManager) traefik_remote() bool {
	reference := parse_image_reference(m.traefik_image) or { return false }
	return reference.remote
}

fn image_up_to_date(remote RegistryImage, running RunningImage) bool {
	if remote.config_digest != '' && running.digest != '' && remote.config_digest == running.digest {
		return true
	}
	if remote.digest != '' && remote.digest == running.digest {
		return true
	}
	return remote.version != '' && running.version != '' && remote.version == running.version
}

fn (m ServerUpdateManager) check_registry_metadata(running RunningImage, running_traefik RunningImage) {
	os_name, arch := host_platform()
	remote := registry_image(m.update_image, os_name, arch) or {
		message := flatten_message('Update check failed: ${err}')
		m.write_state('failed', running, '', message) or {}
		eprintln('cairn server: update check failed: ${err}')
		return
	}
	cairn_up_to_date := image_up_to_date(remote, running)
	mut traefik_up_to_date := true
	mut traefik_remote_image := RegistryImage{}
	if m.traefik_remote() {
		traefik_remote_image = registry_image(m.traefik_image, os_name, arch) or {
			message := flatten_message('Update check failed: ${err}')
			m.write_state('failed', running, '', message) or {}
			eprintln('cairn server: Traefik update check failed: ${err}')
			return
		}
		traefik_up_to_date = running_traefik.digest == '' || image_up_to_date(traefik_remote_image,
			running_traefik)
	}
	if cairn_up_to_date && traefik_up_to_date {
		m.write_state('up_to_date', running, running.version,
			'Cairn is already using the latest image.') or {
			eprintln('cairn server: could not record the update check: ${err}')
		}
		return
	}
	if !cairn_up_to_date {
		version := if remote.version == '' { 'latest' } else { remote.version }
		m.write_state('available', running, version, 'A newer Cairn image is available.') or {
			eprintln('cairn server: could not record the update check: ${err}')
		}
		return
	}
	version := if traefik_remote_image.version == '' {
		'latest'
	} else {
		traefik_remote_image.version
	}
	m.write_state('available', running, version, 'A newer Traefik image is available.') or {
		eprintln('cairn server: could not record the update check: ${err}')
	}
}

fn (m ServerUpdateManager) write_state(status string, running RunningImage, available string, message string) ! {
	path := os.join_path(m.data_dir, 'server-update.state')
	tmp_path := '${path}.new-${time.now().unix_nano()}'
	content := '${status}\n${running.version}\n${available}\n${flatten_message(message)}\n'
	os.write_file(tmp_path, content)!
	defer {
		os.rm(tmp_path) or {}
	}
	os.chmod(tmp_path, 0o600)!
	os.mv(tmp_path, path, overwrite: true)!
}

fn flatten_message(message string) string {
	flat := message.replace('\r', ' ').replace('\n', ' ').trim_space()
	if flat.len > 240 {
		return flat[..240]
	}
	return flat
}

fn image_version(config map[string]json2.Any, fallback string) string {
	labels := (config['Labels'] or { json2.null }).as_map()
	version := (labels['org.opencontainers.image.version'] or { json2.Any('') }).str()
	if version == '' || version == '<nil>' {
		return fallback
	}
	return version
}

fn env_or(name string, fallback string) string {
	value := os.getenv(name)
	return if value == '' { fallback } else { value }
}
