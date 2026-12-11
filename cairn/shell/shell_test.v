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

fn fake_nerdctl(body string) !string {
	path := os.join_path(os.temp_dir(), 'cairn-fake-nerdctl-${os.getpid()}-${time.now().unix_nano()}.sh')
	os.write_file(path, '#!/bin/sh\n${body}')!
	os.chmod(path, 0o755)!
	return path
}
