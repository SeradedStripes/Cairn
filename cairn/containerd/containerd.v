module containerd

import db
import os
import shell
import x.json2

pub struct Client {
pub:
	nerdctl_bin string
	socket      string
	data_dir    string
}

pub struct Container {
pub:
	id     string
	name   string
	image  string
	status string
}

pub fn new(nerdctl_bin string, socket string, data_dir string) Client {
	return Client{
		nerdctl_bin: nerdctl_bin
		socket:      socket
		data_dir:    data_dir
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
	mut containers := []Container{}
	for line in result.stdout.split_into_lines() {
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

// deploy runs the transformed Compose file with an image override for the selected service.
pub fn (c Client) deploy(compose string, service db.Service, deployment db.Deployment) ! {
	app_dir := os.join_path(c.data_dir, 'apps', service.app_uid)
	os.mkdir_all(app_dir, mode: 0o700)!
	os.chmod(app_dir, 0o700)!
	compose_path := os.join_path(app_dir, 'compose.yaml')
	staged_compose_path := '${compose_path}.new-${deployment.uid}'
	override_path := os.join_path(app_dir, 'override-${deployment.uid}.yaml')
	defer {
		os.rm(staged_compose_path) or {}
		os.rm(override_path) or {}
	}
	source := if compose.trim_space() == '' { 'services: {}\n' } else { compose }
	os.write_file(staged_compose_path, source)!
	os.chmod(staged_compose_path, 0o600)!
	os.rename(staged_compose_path, compose_path)!
	override := 'services:\n  ${yaml_string(service.name)}:\n    image: ${yaml_string(deployment.image)}\n'
	os.write_file(override_path, override)!
	os.chmod(override_path, 0o600)!
	project_name := 'cairn-${service.app_uid}'
	result := shell.run(.nerdctl_compose_up, [
		c.nerdctl_bin,
		c.socket,
		project_name,
		compose_path,
		override_path,
		service.name,
	])!
	if result.exit_code != 0 {
		return error('nerdctl compose up failed: ${result.stderr.trim_space()}')
	}
}

fn yaml_string(value string) string {
	return json2.encode(json2.Any(value))
}
