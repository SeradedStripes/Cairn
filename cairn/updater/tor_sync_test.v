module updater

fn test_render_torrc_includes_hidden_services() {
	content := render_torrc([
		TorTarget{
			service_uid: 'svc1'
			port:        25565
			ip:          '10.4.0.9'
		},
		TorTarget{
			service_uid: 'svc2'
			port:        80
			ip:          '10.4.0.10'
		},
	])
	assert content == 'DataDirectory /var/lib/cairn-tor/data\nSocksPort 0\nPublishServerDescriptor 1\n' +
		'HiddenServiceDir /var/lib/cairn-tor/data/svc1\n' +
		'HiddenServicePort 25565 10.4.0.9:25565\n' +
		'HiddenServiceDir /var/lib/cairn-tor/data/svc2\n' +
		'HiddenServicePort 80 10.4.0.10:80\n'
	assert render_torrc([]) == 'DataDirectory /var/lib/cairn-tor/data\nSocksPort 0\nPublishServerDescriptor 1\n'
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
