module containerd

import shell
import db

pub struct Client {
pub:
	nerdctl_bin string
	socket      string
}

pub struct Container {
pub:
	id     string
	name   string
	image  string
	status string
}

pub fn new(nerdctl_bin string, socket string) Client {
	return Client{
		nerdctl_bin: nerdctl_bin
		socket:      socket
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

// deploy pulls the image and starts a replacement before removing older service containers.
pub fn (c Client) deploy(service db.Service, deployment db.Deployment) ! {
	old_containers := shell.run(.nerdctl_service_containers, [
		c.nerdctl_bin,
		c.socket,
		service.uid,
	])!
	if old_containers.exit_code != 0 {
		return error('nerdctl service container lookup failed: ${old_containers.stderr.trim_space()}')
	}
	pull := shell.run(.nerdctl_pull, [c.nerdctl_bin, c.socket, deployment.image])!
	if pull.exit_code != 0 {
		return error('nerdctl pull failed: ${pull.stderr.trim_space()}')
	}
	name := 'cairn-${service.uid}-${deployment.uid}'
	start := shell.run(.nerdctl_run, [
		c.nerdctl_bin,
		c.socket,
		name,
		service.uid,
		deployment.uid,
		deployment.image,
	])!
	if start.exit_code != 0 {
		return error('nerdctl run failed: ${start.stderr.trim_space()}')
	}
	mut old_ids := []string{}
	for line in old_containers.stdout.split_into_lines() {
		id := line.trim_space()
		if id != '' {
			old_ids << id
		}
	}
	if old_ids.len > 0 {
		mut args := [c.nerdctl_bin, c.socket]
		args << old_ids
		remove := shell.run(.nerdctl_rm, args)!
		if remove.exit_code != 0 {
			return error('new container started but old service containers could not be removed: ${remove.stderr.trim_space()}')
		}
	}
}
