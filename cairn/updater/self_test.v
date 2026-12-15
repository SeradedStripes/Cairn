module updater

struct TestReleaseSource {
	release Release
}

struct TestReleaseInstaller {
	fail bool
}

fn (s TestReleaseSource) latest() !Release {
	return s.release
}

fn (i TestReleaseInstaller) install(_release Release) ! {
	if i.fail {
		return error('install failed')
	}
}

fn test_release_version_comparison() {
	assert is_newer_version('0.0.2', '0.0.1')!
	assert is_newer_version('v1.0.0', '0.9.9')!
	assert !is_newer_version('1.2.0', '1.2')!
	assert !is_newer_version('1.0.0', '1.0.0')!
}

fn test_invalid_release_version_is_rejected() {
	version_parts('1.0.0-rc1') or {
		assert err.str().contains('version is invalid')
		return
	}
	assert false, 'expected a prerelease version to be rejected'
}

fn test_release_requires_https_and_checksum() {
	validate_release(Release{
		version: '1.0.0'
		url:     'http://example.test/cairn'
		sha256:  'a'.repeat(64)
	}) or {
		assert err.str().contains('HTTPS')
		return
	}
	assert false, 'expected HTTP release URL to be rejected'
	validate_release(Release{
		version: '1.0.0'
		url:     'https://example.test/cairn'
		sha256:  'invalid'
	}) or {
		assert err.str().contains('checksum')
		return
	}
	assert false, 'expected invalid checksum to be rejected'
}

fn test_self_updater_installs_only_new_versions() {
	source := TestReleaseSource{
		release: Release{
			version: '0.0.2'
			url:     'https://example.test/cairn'
			sha256:  'a'.repeat(64)
		}
	}
	self_updater := new_self('0.0.1', source, TestReleaseInstaller{})
	assert self_updater.run_once()!
	same := new_self('0.0.2', source, TestReleaseInstaller{})
	assert !same.run_once()!
}

fn test_self_updater_propagates_install_failure() {
	source := TestReleaseSource{
		release: Release{
			version: '0.0.2'
			url:     'https://example.test/cairn'
			sha256:  'a'.repeat(64)
		}
	}
	self_updater := new_self('0.0.1', source, TestReleaseInstaller{
		fail: true
	})
	self_updater.run_once() or {
		assert err.str().contains('install failed')
		return
	}
	assert false, 'expected installation to fail'
}
