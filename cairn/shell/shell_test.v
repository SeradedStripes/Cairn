module shell

import os
import time

fn test_run_captures_stdout() {
	fake := fake_nerdctl('echo version-ok\n')!
	defer {
		os.rm(fake) or {}
	}
	result := run(.nerdctl_version, [fake, '/tmp/cairn-test.sock'])!
	assert result.exit_code == 0
	assert result.stdout.trim_space() == 'version-ok'
	assert result.stderr == ''
}

fn test_run_captures_stderr_and_exit_code() {
	fake := fake_nerdctl('echo version-bad >&2\nexit 3\n')!
	defer {
		os.rm(fake) or {}
	}
	result := run(.nerdctl_version, [fake, '/tmp/cairn-test.sock'])!
	assert result.exit_code == 3
	assert result.stdout == ''
	assert result.stderr.trim_space() == 'version-bad'
}

fn test_update_start_runs_helper_with_explicit_host_mounts() {
	log_path := os.join_path(os.temp_dir(), 'cairn-update-start-test-${os.getpid()}-${time.now().unix_nano()}.log')
	fake := os.join_path(os.temp_dir(), 'cairn-fake-update-nerdctl-${os.getpid()}-${time.now().unix_nano()}.sh')
	compose_env := os.join_path(os.temp_dir(), 'cairn-update-env-${os.getpid()}-${time.now().unix_nano()}')
	defer {
		os.rm(fake) or {}
		os.rm(log_path) or {}
		os.rm(compose_env) or {}
	}
	os.write_file(fake, '#!/bin/sh\nprintf "%s\\n" "$*" >> "${log_path}"\nif [ "$3" = inspect ]; then\n\tif [ "$6" = cairn-update-runner ]; then exit 1; fi\n\tprintf "false\\n"\nfi\nif [ "$3" = rm ]; then exit 0; fi\n')!
	os.chmod(fake, 0o755)!
	os.write_file(compose_env, 'CONTAINERD_SOCKET=/tmp/containerd.sock\nCAIRN_DATA_DIR=/tmp/cairn-data\nCAIRN_COMPOSE_FILE=/etc/cairn/compose.yaml\nCAIRN_COMPOSE_ENV=/etc/cairn/compose.env\nNERDCTL_DATA_DIR=/var/lib/nerdctl\nCONTAINERD_ROOT_DIR=/var/lib/containerd\nNERDCTL_BIN=/usr/bin/nerdctl\nCNI_BIN_DIR=/usr/libexec/cni\nCNI_CONF_DIR=/etc/cni/net.d\nCNI_DATA_DIR=/var/lib/cni\n')!
	result := run(.nerdctl_update_start, [
		fake,
		'/tmp/containerd.sock',
		'ghcr.io/seradedstripes/cairn:v0.0.1',
		'check',
		'v0.0.1',
		'/var/lib/cairn',
		'8080',
		'12345',
		'ghcr.io/seradedstripes/cairn:latest',
		'always',
		compose_env,
		'ghcr.io/seradedstripes/cairn-traefik:latest',
	])!
	assert result.exit_code == 0
	log := os.read_file(log_path)!
	assert log.contains('run --detach')
	assert log.contains('--volume /tmp/cairn-data:/var/lib/cairn')
	assert log.contains('--volume /usr/bin/nerdctl:/usr/bin/nerdctl:ro')
	assert log.contains('--env CAIRN_UPDATE_IMAGE=ghcr.io/seradedstripes/cairn:latest')
	assert log.contains('--env CAIRN_TRAEFIK_IMAGE=ghcr.io/seradedstripes/cairn-traefik:latest')
	assert log.contains('--entrypoint /bin/sh')
	assert log.contains('/usr/local/bin/cairn-update-helper')
	assert log.contains('ghcr.io/seradedstripes/cairn:v0.0.1 /usr/local/bin/cairn-update-helper check /var/lib/cairn/server-update.state v0.0.1 8080 12345')
}

fn fake_nerdctl(body string) !string {
	path := os.join_path(os.temp_dir(), 'cairn-fake-nerdctl-${os.getpid()}-${time.now().unix_nano()}.sh')
	os.write_file(path, '#!/bin/sh\n${body}')!
	os.chmod(path, 0o755)!
	return path
}
