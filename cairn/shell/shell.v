module shell

import os
import time

pub struct Result {
pub:
	stdout    string
	stderr    string
	exit_code int
}

// Script identifies a shell script embedded in the binary.
pub enum Script {
	nerdctl_version
	nerdctl_ps
	nerdctl_ps_all
	nerdctl_mount
	nerdctl_umount
	nerdctl_tor_run
	nerdctl_image_exists
	nerdctl_compose_up
	nerdctl_compose_stop
	nerdctl_compose_restart
	nerdctl_traefik_recreate
	nerdctl_stats
	nerdctl_pid
	nerdctl_pids
	nerdctl_inspect_all
	nerdctl_images
	nerdctl_pull
	nerdctl_login
	nerdctl_service_containers
	nerdctl_network_inspect
	nerdctl_network_create
	nerdctl_inspect
	nerdctl_update_start
	nerdctl_rm
	nerdctl_compose_containers
	nerdctl_logs
}

// run executes an embedded script with the given arguments.
// The script runs under sh with a clean argument list, and its stdout and stderr are captured separately.
pub fn run(script Script, args []string) !Result {
	work_dir := os.join_path(os.temp_dir(), 'cairn-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir(work_dir, mode: 0o700)!
	defer {
		os.rmdir_all(work_dir) or {}
	}
	stdout_path := os.join_path(work_dir, 'stdout')
	stderr_path := os.join_path(work_dir, 'stderr')
	script_command := 'exec 1>${quote(stdout_path)} 2>${quote(stderr_path)}; ${source(script)}'
	mut command := ['/bin/sh', '-c', script_command, 'cairn']
	command << args
	process := os.exec(command)
	stdout := os.read_file(stdout_path) or { '' }
	mut stderr := os.read_file(stderr_path) or { '' }
	if process.exit_code != 0 && stderr == '' {
		stderr = process.output
	}
	return Result{
		stdout:    stdout
		stderr:    stderr
		exit_code: process.exit_code
	}
}

fn source(script Script) string {
	return match script {
		.nerdctl_version { $embed_file('scripts/nerdctl_version.sh').to_string() }
		.nerdctl_ps { $embed_file('scripts/nerdctl_ps.sh').to_string() }
		.nerdctl_ps_all { $embed_file('scripts/nerdctl_ps_all.sh').to_string() }
		.nerdctl_mount { $embed_file('scripts/nerdctl_mount.sh').to_string() }
		.nerdctl_umount { $embed_file('scripts/nerdctl_umount.sh').to_string() }
		.nerdctl_tor_run { $embed_file('scripts/nerdctl_tor_run.sh').to_string() }
		.nerdctl_image_exists { $embed_file('scripts/nerdctl_image_exists.sh').to_string() }
		.nerdctl_compose_up { $embed_file('scripts/nerdctl_compose_up.sh').to_string() }
		.nerdctl_compose_stop { $embed_file('scripts/nerdctl_compose_stop.sh').to_string() }
		.nerdctl_compose_restart { $embed_file('scripts/nerdctl_compose_restart.sh').to_string() }
		.nerdctl_traefik_recreate { $embed_file('scripts/nerdctl_traefik_recreate.sh').to_string() }
		.nerdctl_stats { $embed_file('scripts/nerdctl_stats.sh').to_string() }
		.nerdctl_pid { $embed_file('scripts/nerdctl_pid.sh').to_string() }
		.nerdctl_pids { $embed_file('scripts/nerdctl_pids.sh').to_string() }
		.nerdctl_inspect_all { $embed_file('scripts/nerdctl_inspect_all.sh').to_string() }
		.nerdctl_images { $embed_file('scripts/nerdctl_images.sh').to_string() }
		.nerdctl_pull { $embed_file('scripts/nerdctl_pull.sh').to_string() }
		.nerdctl_login { $embed_file('scripts/nerdctl_login.sh').to_string() }
		.nerdctl_service_containers {
			$embed_file('scripts/nerdctl_service_containers.sh').to_string()
		}
		.nerdctl_network_inspect { $embed_file('scripts/nerdctl_network_inspect.sh').to_string() }
		.nerdctl_network_create { $embed_file('scripts/nerdctl_network_create.sh').to_string() }
		.nerdctl_inspect { $embed_file('scripts/nerdctl_inspect.sh').to_string() }
		.nerdctl_update_start { $embed_file('scripts/nerdctl_update_start.sh').to_string() }
		.nerdctl_rm { $embed_file('scripts/nerdctl_rm.sh').to_string() }
		.nerdctl_compose_containers {
			$embed_file('scripts/nerdctl_compose_containers.sh').to_string()
		}
		.nerdctl_logs { $embed_file('scripts/nerdctl_logs.sh').to_string() }
	}
}

fn quote(value string) string {
	return "'" + value.replace("'", "'\\''") + "'"
}
