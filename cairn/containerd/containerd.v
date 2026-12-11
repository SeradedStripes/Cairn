module containerd

import shell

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
