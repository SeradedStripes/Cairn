module updater

import os
import time
import x.json2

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

fn test_server_update_manager_writes_flattened_state() {
	data_dir := os.join_path(os.temp_dir(), 'cairn-server-update-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(data_dir)!
	defer {
		os.rmdir_all(data_dir) or {}
	}
	manager := ServerUpdateManager{
		data_dir: data_dir
	}
	running := RunningImage{
		version: 'v0.0.1'
		digest:  'sha256:old'
	}
	manager.write_state('available', running, 'v0.0.2', 'line one\nline two')!
	manager.write_state('available', running, 'v0.0.3', 'replaced')!
	mut lines := os.read_lines(os.join_path(data_dir, 'server-update.state'))!
	assert lines.len == 4
	assert lines[0] == 'available'
	assert lines[1] == 'v0.0.1'
	assert lines[2] == 'v0.0.3'
	assert lines[3] == 'replaced'
	manager.write_state('up_to_date', running, 'v0.0.1', 'line one\nline two')!
	lines = os.read_lines(os.join_path(data_dir, 'server-update.state'))!
	assert lines[3] == 'line one line two'
}

fn test_uses_registry_metadata_requires_remote_always() {
	assert ServerUpdateManager{
		update_image: 'ghcr.io/seradedstripes/cairn:latest'
		pull_policy:  'always'
	}.uses_registry_metadata()
	assert !ServerUpdateManager{
		update_image: 'ghcr.io/seradedstripes/cairn:latest'
		pull_policy:  'never'
	}.uses_registry_metadata()
	assert !ServerUpdateManager{
		update_image: 'cairn:update-ci'
		pull_policy:  'always'
	}.uses_registry_metadata()
}

fn test_image_version_uses_oci_label_and_fallback() {
	config := {
		'Labels': json2.Any({
			'org.opencontainers.image.version': json2.Any('v0.0.2')
		})
	}
	assert image_version(config, 'fallback') == 'v0.0.2'
	assert image_version({}, 'fallback') == 'fallback'
}
