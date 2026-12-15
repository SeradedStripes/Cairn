module updater

import crypto.sha256
import net.http
import os
import time
import x.json2

pub const cairn_version = '0.1.11'

const default_self_poll_seconds = 21600
const max_release_size = 268435456
const max_manifest_size = 65536

pub struct Release {
pub:
	version string
	url     string
	sha256  string
}

pub interface ReleaseSource {
	latest() !Release
}

pub interface ReleaseInstaller {
	install(release Release) !
}

struct HTTPReleaseSource {
	manifest_url string
}

struct BinaryInstaller {}

// SelfUpdater checks for a newer Cairn release and installs it when available.
pub struct SelfUpdater {
pub:
	current_version string
	source          ReleaseSource
	installer       ReleaseInstaller
}

pub fn new_self(current_version string, source ReleaseSource, installer ReleaseInstaller) SelfUpdater {
	return SelfUpdater{
		current_version: current_version
		source:          source
		installer:       installer
	}
}

// run_once installs the latest release only when its version is newer.
pub fn (s SelfUpdater) run_once() !bool {
	release := s.source.latest()!
	if !is_newer_version(release.version, s.current_version)! {
		return false
	}
	validate_release(release)!
	s.installer.install(release)!
	return true
}

// run_self checks a configured HTTPS release manifest periodically.
pub fn run_self(manifest_url string, poll_seconds int) {
	if !manifest_url.starts_with('https://') {
		eprintln('cairn self updater: manifest URL must use HTTPS')
		return
	}
	interval := if poll_seconds > 0 { poll_seconds } else { default_self_poll_seconds }
	mut self_updater := new_self(cairn_version, HTTPReleaseSource{
		manifest_url: manifest_url
	}, BinaryInstaller{})
	for {
		self_updater.run_once() or { eprintln('cairn self updater: ${err}') }
		time.sleep(time.second * interval)
	}
}

fn (s HTTPReleaseSource) latest() !Release {
	if !s.manifest_url.starts_with('https://') {
		return error('release manifest URL must use HTTPS')
	}
	response := get_https(s.manifest_url, max_manifest_size)!
	if response.status_code != 200 {
		return error('release manifest request failed (${response.status_code})')
	}
	release := json2.decode[Release](response.body, json2.DecoderOptions{})!
	validate_release(release)!
	return release
}

fn (i BinaryInstaller) install(release Release) ! {
	if !release.url.starts_with('https://') {
		return error('release binary URL must use HTTPS')
	}
	response := get_https(release.url, max_release_size)!
	if response.status_code != 200 {
		return error('release download failed (${response.status_code})')
	}
	if response.body.len == 0 || response.body.len > max_release_size {
		return error('release binary size is invalid')
	}
	if sha256.hexhash(response.body) != release.sha256.to_lower() {
		return error('release binary checksum mismatch')
	}
	current_path := os.executable()
	if current_path == '' || !os.is_file(current_path) {
		return error('could not locate the running Cairn executable')
	}
	staged_path := '${current_path}.new-${os.getpid()}'
	backup_path := '${current_path}.old-${os.getpid()}'
	cleanup_old_binaries(current_path)!
	defer {
		os.rm(staged_path) or {}
	}
	os.write_file(staged_path, response.body)!
	os.chmod(staged_path, 0o755)!
	os.cp(current_path, backup_path, os.CopyParams{ fail_if_exists: true })!
	os.rename(staged_path, current_path) or {
		os.rm(backup_path) or {}
		return error('could not replace Cairn executable: ${err}')
	}
	mut env := []string{}
	for key, value in os.environ() {
		env << '${key}=${value}'
	}
	args := if os.args.len > 1 { os.args[1..] } else { []string{} }
	os.execve(current_path, args, env) or {
		os.rename(backup_path, current_path) or {
			return error('could not start updated Cairn and could not restore the previous executable: ${err}')
		}
		return error('could not start updated Cairn: ${err}')
	}
}

fn get_https(url string, max_size int) !http.Response {
	if !url.starts_with('https://') {
		return error('release URLs must use HTTPS')
	}
	mut request := http.Request{
		url:                url
		allow_redirect:     false
		stop_copying_limit: i64(max_size + 1)
	}
	response := request.do()!
	if response.body.len > max_size {
		return error('release response is too large')
	}
	return response
}

fn cleanup_old_binaries(current_path string) ! {
	dir := os.dir(current_path)
	prefix := '${os.file_name(current_path)}.old-'
	for entry in os.ls(dir)! {
		if entry.starts_with(prefix) {
			os.rm(os.join_path(dir, entry))!
		}
	}
}

fn validate_release(release Release) ! {
	if version_parts(release.version)!.len == 0 {
		return error('release version is invalid')
	}
	if !release.url.starts_with('https://') {
		return error('release binary URL must use HTTPS')
	}
	if release.sha256.len != 64 {
		return error('release checksum must be 64 hexadecimal characters')
	}
	for ch in release.sha256 {
		if !((ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`) || (ch >= `A` && ch <= `F`)) {
			return error('release checksum must be 64 hexadecimal characters')
		}
	}
}

fn is_newer_version(latest string, current string) !bool {
	latest_parts := version_parts(latest)!
	current_parts := version_parts(current)!
	width := if latest_parts.len > current_parts.len { latest_parts.len } else { current_parts.len }
	for i in 0 .. width {
		latest_part := if i < latest_parts.len { latest_parts[i] } else { 0 }
		current_part := if i < current_parts.len { current_parts[i] } else { 0 }
		if latest_part > current_part {
			return true
		}
		if latest_part < current_part {
			return false
		}
	}
	return false
}

fn version_parts(value string) ![]int {
	clean := value.trim_left('v')
	if clean == '' {
		return error('version is empty')
	}
	parts := clean.split('.')
	mut parsed := []int{cap: parts.len}
	for part in parts {
		if part == '' {
			return error('version is invalid: ${value}')
		}
		for ch in part {
			if ch < `0` || ch > `9` {
				return error('version is invalid: ${value}')
			}
		}
		parsed << part.int()
	}
	return parsed
}
