module updater

import containerd
import db
import os
import shell
import time
import x.json2

pub struct TorSyncConfig {
pub:
	enabled       bool
	nerdctl_bin   string
	socket        string
	data_dir      string
	image         string
	proxy_network string
}

struct TorTarget {
	service_uid string
	identity    db.OnionIdentity
}

// run_tor_sync reconciles the Tor container with stored onion identities.
// It syncs once immediately and then rechecks on the sync interval.
// Tor is recreated only when the rendered config changes or Tor is not running.
pub fn run_tor_sync(store &db.Client, nerdctl containerd.Client, cfg TorSyncConfig, poll_seconds int) {
	if !cfg.enabled {
		return
	}
	mut interval := time.second * poll_seconds
	if interval < traefik_sync_interval {
		interval = traefik_sync_interval
	}
	mut last_error := ''
	for {
		sync_tor_once(store, nerdctl, cfg) or {
			message := normalize_sync_error('${err}')
			if message != last_error {
				eprintln('cairn tor sync: ${message}')
				last_error = message
			}
		}
		time.sleep(interval)
	}
}

fn sync_tor_once(store &db.Client, nerdctl containerd.Client, cfg TorSyncConfig) ! {
	mut targets := []TorTarget{}
	for service in store.all_services()! {
		if !service.tor_enabled {
			continue
		}
		identity := store.ensure_onion_identity(service.uid)!
		targets << TorTarget{
			service_uid: service.uid
			identity:    identity
		}
	}
	if (store.get_setting('cairn_tor_enabled') or { '' }) == '1' {
		identity := store.ensure_onion_identity('self')!
		targets << TorTarget{
			service_uid: 'self'
			identity:    identity
		}
	}
	if targets.len == 0 {
		if tor_container_exists(cfg) {
			remove_tor_container(cfg)
		}
		return
	}
	traefik_ip := '127.0.0.1'
	tor_dir := os.join_path(cfg.data_dir, 'tor')
	data_dir := os.join_path(tor_dir, 'data')
	os.mkdir_all(data_dir, mode: 0o700)!
	os.chmod(tor_dir, 0o700)!
	os.chmod(data_dir, 0o700)!
	mut keys_changed := false
	for target in targets {
		service_dir := os.join_path(data_dir, target.service_uid)
		os.mkdir_all(service_dir, mode: 0o700)!
		os.chmod(service_dir, 0o700)!
		chown_to_dir_owner(service_dir, data_dir)
		os.rm(os.join_path(service_dir, 'private_key')) or {}
		secret_key_path := os.join_path(service_dir, 'hs_ed25519_secret_key')
		if write_tor_bytes(secret_key_path, db.onion_secret_key_file(target.identity.private_key)!,
			0o600)! {
			keys_changed = true
		}
		chown_to_dir_owner(secret_key_path, data_dir)
		public_key_path := os.join_path(service_dir, 'hs_ed25519_public_key')
		if write_tor_bytes(public_key_path, db.onion_public_key_file(target.identity.private_key)!,
			0o600)! {
			keys_changed = true
		}
		chown_to_dir_owner(public_key_path, data_dir)
		hostname_path := os.join_path(service_dir, 'hostname')
		write_tor_file(hostname_path, target.identity.hostname + '\n', 0o600)!
		chown_to_dir_owner(hostname_path, data_dir)
	}
	content := render_torrc(targets, traefik_ip)
	torrc_path := os.join_path(tor_dir, 'torrc')
	current := os.read_file(torrc_path) or { '' }
	running := tor_container_running(cfg)
	if current == content && running && !keys_changed {
		return
	}
	// Ensure every replacement prerequisite succeeds before touching the live config.
	// A failed prerequisite must leave the previous torrc and container untouched.
	ensure_tor_image(cfg)!
	write_tor_file(torrc_path, content, 0o644)!
	chown_to_dir_owner(torrc_path, data_dir)
	remove_tor_container(cfg)
	run_tor_container(cfg) or {
		// Restore the previous torrc and restart Tor from it on a best-effort basis.
		// The next sync pass retries the new config either way.
		if current != '' {
			write_tor_file(torrc_path, current, 0o644) or {}
		}
		remove_tor_container(cfg)
		run_tor_container(cfg) or {}
		return err
	}
	eprintln('cairn tor sync: restarted Tor with ${targets.len} onion service(s)')
}

// render_torrc renders the Tor configuration for the given onion targets.
fn render_torrc(targets []TorTarget, traefik_ip string) string {
	mut content := 'DataDirectory /var/lib/cairn-tor/data\nSocksPort 0\nPublishServerDescriptor 1\n'
	for target in targets {
		content += 'HiddenServiceDir /var/lib/cairn-tor/data/${target.service_uid}\n'
		content += 'HiddenServicePort 80 ${traefik_ip}:80\n'
	}
	return content
}

// valid_tor_target_ip reports whether an address is safe to render into torrc.
fn valid_tor_target_ip(ip string) bool {
	if ip == '' || ip.len > 45 {
		return false
	}
	for ch in ip {
		if !(ch.is_alnum() || ch == `.` || ch == `:` || ch == `-`) {
			return false
		}
	}
	return true
}

fn write_tor_file(path string, content string, mode int) ! {
	if (os.read_file(path) or { '' }) == content {
		os.chmod(path, mode)!
		return
	}
	staged := '${path}.new-${os.getpid()}'
	defer {
		os.rm(staged) or {}
	}
	os.write_file(staged, content)!
	os.chmod(staged, mode)!
	os.rename(staged, path)!
	os.chmod(path, mode)!
}

// write_tor_bytes writes binary Tor key files atomically and reports whether the content changed.
fn write_tor_bytes(path string, content []u8, mode int) !bool {
	existing := os.read_bytes(path) or { []u8{} }
	if existing == content {
		os.chmod(path, mode)!
		return false
	}
	staged := '${path}.new-${os.getpid()}'
	defer {
		os.rm(staged) or {}
	}
	os.write_file_array(staged, content)!
	os.chmod(staged, mode)!
	os.rename(staged, path)!
	os.chmod(path, mode)!
	return true
}

fn chown_to_dir_owner(path string, dir string) {
	info := os.stat(dir) or { return }
	os.chown(path, int(info.uid), int(info.gid)) or {}
}

// tor_container_exists reports whether the cairn-tor container exists.
fn tor_container_exists(cfg TorSyncConfig) bool {
	if cfg.nerdctl_bin == '' || cfg.socket == '' {
		return false
	}
	result := shell.run(.nerdctl_inspect, [cfg.nerdctl_bin, cfg.socket, 'cairn-tor']) or {
		return false
	}
	return result.exit_code == 0
}

// tor_container_running reports whether the cairn-tor container is running.
fn tor_container_running(cfg TorSyncConfig) bool {
	if cfg.nerdctl_bin == '' || cfg.socket == '' {
		return false
	}
	result := shell.run(.nerdctl_inspect, [cfg.nerdctl_bin, cfg.socket, 'cairn-tor']) or {
		return false
	}
	if result.exit_code != 0 {
		return false
	}
	return parse_tor_container_running(result.stdout)
}

// parse_tor_container_running reads State.Status from dockercompat inspect JSON.
fn parse_tor_container_running(output string) bool {
	containers := json2.decode[[]json2.Any](output, json2.DecoderOptions{}) or { return false }
	if containers.len == 0 {
		return false
	}
	state := (containers[0].as_map()['State'] or { json2.null }).as_map()
	return (state['Status'] or { json2.Any('') }).str() == 'running'
}

fn remove_tor_container(cfg TorSyncConfig) {
	if cfg.nerdctl_bin == '' || cfg.socket == '' {
		return
	}
	shell.run(.nerdctl_rm, [cfg.nerdctl_bin, cfg.socket, 'cairn-tor']) or {}
}

// ensure_tor_image pulls the Tor image only when it is not present locally.
fn ensure_tor_image(cfg TorSyncConfig) ! {
	if cfg.image == '' {
		return error('Tor image is not configured')
	}
	present := shell.run(.nerdctl_image_exists, [cfg.nerdctl_bin, cfg.socket, cfg.image])!
	if present.exit_code == 0 {
		return
	}
	pulled := shell.run(.nerdctl_pull, [cfg.nerdctl_bin, cfg.socket, cfg.image])!
	if pulled.exit_code != 0 {
		return error('nerdctl pull failed for ${cfg.image}: ${pulled.stderr.trim_space()}')
	}
}

fn run_tor_container(cfg TorSyncConfig) ! {
	tor_dir := os.join_path(cfg.data_dir, 'tor')
	result := shell.run(.nerdctl_tor_run, [
		cfg.nerdctl_bin,
		cfg.socket,
		cfg.image,
		host_mount_path(tor_dir),
		cfg.proxy_network,
	])!
	if result.exit_code != 0 {
		return error('nerdctl run cairn-tor failed: ${result.stderr.trim_space()}')
	}
}

// host_mount_path translates a path in this mount namespace to its host path.
// Nerdctl resolves bind mount sources on the host, where the data directory
// may live at a different path than inside the Cairn container.
fn host_mount_path(path string) string {
	content := os.read_file('/proc/self/mountinfo') or { return path }
	return parse_host_mount_path(content, path)
}

// parse_host_mount_path finds the longest mount covering path and rewrites it to the host source.
fn parse_host_mount_path(mountinfo string, path string) string {
	mut best := ''
	mut best_len := -1
	for line in mountinfo.split_into_lines() {
		fields := line.split(' ').filter(it != '')
		if fields.len < 5 {
			continue
		}
		mountpoint := unescape_mountinfo(fields[4])
		if mountpoint.len <= best_len {
			continue
		}
		if path == mountpoint || path.starts_with(mountpoint.trim_right('/') + '/') {
			best_len = mountpoint.len
			best = unescape_mountinfo(fields[3]).trim_right('/') + path[mountpoint.len..]
		}
	}
	if best == '' {
		return path
	}
	if !best.starts_with('/') {
		return '/' + best
	}
	return best
}

// unescape_mountinfo decodes the octal escapes used in mountinfo paths.
fn unescape_mountinfo(value string) string {
	mut result := value.replace('\\040', ' ')
	result = result.replace('\\011', '\t')
	result = result.replace('\\012', '\n')
	return result.replace('\\134', '\\')
}
