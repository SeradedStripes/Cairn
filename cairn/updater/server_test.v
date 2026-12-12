module updater

import os
import time

fn test_server_update_manager_defaults_to_not_checked() {
	data_dir := os.join_path(os.temp_dir(), 'cairn-server-update-test-${os.getpid()}-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(data_dir) or {}
	}
	manager := new_server_update_manager('/usr/bin/nerdctl', '/tmp/containerd.sock', data_dir,
		'8080')
	status := manager.status()
	assert status.status == 'not_checked'
	assert status.current_version == cairn_version
}

fn test_server_update_manager_reads_helper_status() {
	data_dir := os.join_path(os.temp_dir(), 'cairn-server-update-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(data_dir)!
	defer {
		os.rmdir_all(data_dir) or {}
	}
	os.write_file(os.join_path(data_dir, 'server-update.state'),
		'available\nv0.0.1\nv0.0.2\nA newer Cairn image is available.\n')!
	manager := new_server_update_manager('/usr/bin/nerdctl', '/tmp/containerd.sock', data_dir,
		'8080')
	status := manager.status()
	assert status.status == 'available'
	assert status.current_version == cairn_version
	assert status.available_version == 'v0.0.2'
	assert status.message == 'A newer Cairn image is available.'
}
