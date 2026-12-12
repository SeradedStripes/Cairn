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
	web_port        string
	update_image    string
	pull_policy     string
}

pub fn new_server_update_manager(nerdctl_bin string, socket string, data_dir string, web_port string) ServerUpdateManager {
	return ServerUpdateManager{
		nerdctl_bin:     nerdctl_bin
		socket:          socket
		data_dir:        data_dir
		current_version: cairn_version
		web_port:        web_port
		update_image:    env_or('CAIRN_UPDATE_IMAGE', 'ghcr.io/seradedstripes/cairn:latest')
		pull_policy:     env_or('CAIRN_UPDATE_PULL_POLICY', 'always')
	}
}

pub fn (m ServerUpdateManager) status() ServerUpdateStatus {
	current_version := if m.current_version == '' { cairn_version } else { m.current_version }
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
	job_id := time.now().unix_nano().str()
	started := shell.run(.nerdctl_update_start, [
		m.nerdctl_bin,
		m.socket,
		image,
		action,
		m.current_version,
		m.data_dir,
		m.web_port,
		job_id,
		m.update_image,
		m.pull_policy,
	])!
	if started.exit_code != 0 {
		return error('could not start the Cairn update helper: ${started.stderr.trim_space()}')
	}
}

fn env_or(name string, fallback string) string {
	value := os.getenv(name)
	return if value == '' { fallback } else { value }
}
