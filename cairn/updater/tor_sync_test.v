module updater

import os
import time

fn test_write_tor_bytes_preserves_binary_and_reports_change() {
	dir := os.join_path(os.temp_dir(), 'cairn-tor-bytes-test-${os.getpid()}-${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'hs_ed25519_secret_key')
	mut content := '== ed25519v1-secret: type0 =='.bytes()
	content << u8(0)
	content << u8(0)
	content << u8(0)
	content << u8(0)
	content << u8(255)
	assert write_tor_bytes(path, content, 0o600)!
	assert os.read_bytes(path)! == content
	assert !write_tor_bytes(path, content, 0o600)!
	content << u8(1)
	assert write_tor_bytes(path, content, 0o600)!
	assert os.read_bytes(path)! == content
}

fn test_render_torrc_includes_hidden_services() {
	content := render_torrc([
		TorTarget{
			service_uid: 'svc1'
		},
		TorTarget{
			service_uid: 'svc2'
		},
	], '10.4.0.2')
	assert content == 'DataDirectory /var/lib/cairn-tor/data\nSocksPort 0\nPublishServerDescriptor 1\n' +
		'HiddenServiceDir /var/lib/cairn-tor/data/svc1\n' +
		'HiddenServicePort 80 10.4.0.2:80\n' +
		'HiddenServiceDir /var/lib/cairn-tor/data/svc2\n' +
		'HiddenServicePort 80 10.4.0.2:80\n'
	assert render_torrc([], '10.4.0.2') == 'DataDirectory /var/lib/cairn-tor/data\nSocksPort 0\nPublishServerDescriptor 1\n'
}

fn test_valid_tor_target_ip() {
	assert valid_tor_target_ip('10.4.0.9')
	assert valid_tor_target_ip('2001:db8::1')
	assert !valid_tor_target_ip('')
	assert !valid_tor_target_ip('10.4.0.9 evil')
	assert !valid_tor_target_ip('10.4.0.9\nHiddenServicePort 22 1.2.3.4:22')
	assert !valid_tor_target_ip('a'.repeat(46))
}

fn test_parse_host_mount_path() {
	mountinfo := '36 35 98:0 / /mnt rw,noatime - ext3 /dev/root rw,errors=continue\n' +
		'40 30 8:1 /home/runner/work/_temp/cairn-data /var/lib/cairn rw,relatime - ext4 /dev/sda1 rw\n' +
		'41 30 0:52 / / rw,relatime - overlay overlay rw\n'
	// The data directory bind mount wins over the root mount.
	assert parse_host_mount_path(mountinfo, '/var/lib/cairn/tor') == '/home/runner/work/_temp/cairn-data/tor'
	assert parse_host_mount_path(mountinfo, '/var/lib/cairn') == '/home/runner/work/_temp/cairn-data'
	// Paths outside every mount keep their form through the root mount.
	assert parse_host_mount_path(mountinfo, '/etc/cairn/config.json') == '/etc/cairn/config.json'
	assert parse_host_mount_path(mountinfo, '/var/lib/cairn-other/tor') == '/var/lib/cairn-other/tor'
	assert parse_host_mount_path('', '/var/lib/cairn/tor') == '/var/lib/cairn/tor'
}

fn test_unescape_mountinfo() {
	assert unescape_mountinfo('/home/runner/my\\040data') == '/home/runner/my data'
	assert unescape_mountinfo('/plain/path') == '/plain/path'
}

fn test_parse_tor_container_running() {
	assert parse_tor_container_running('[{"State":{"Status":"running"}}]')
	assert !parse_tor_container_running('[{"State":{"Status":"exited"}}]')
	assert !parse_tor_container_running('[]')
	assert !parse_tor_container_running('not json')
	assert !parse_tor_container_running('[{"Config":{}}]')
}
