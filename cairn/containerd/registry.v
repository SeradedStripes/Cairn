module containerd

import os
import shell
import x.json2

const ghcr_registry = 'ghcr.io'

pub struct RegistryAuth {
pub:
	username string
	token    string
}

fn registry_auth_path(data_dir string) string {
	return os.join_path(data_dir, 'registry', 'ghcr.json')
}

// save_registry_auth stores GHCR credentials for runtime pulls.
// The token is stored on disk with owner-only permissions.
pub fn save_registry_auth(data_dir string, auth RegistryAuth) ! {
	dir := os.join_path(data_dir, 'registry')
	os.mkdir_all(dir, mode: 0o700)!
	os.chmod(dir, 0o700)!
	path := registry_auth_path(data_dir)
	staged := '${path}.new-${os.getpid()}'
	content := '{"username":${json2.Any(auth.username).json_str()},"token":${json2.Any(auth.token).json_str()}}'
	os.write_file(staged, content)!
	os.chmod(staged, 0o600)!
	os.rename(staged, path)!
	os.chmod(path, 0o600)!
}

// clear_registry_auth removes stored GHCR credentials.
pub fn clear_registry_auth(data_dir string) {
	path := registry_auth_path(data_dir)
	os.rm(path) or {}
}

// load_registry_auth reads stored GHCR credentials.
// Missing or invalid credentials are treated as not configured.
pub fn load_registry_auth(data_dir string) ?RegistryAuth {
	content := os.read_file(registry_auth_path(data_dir)) or { return none }
	doc := json2.decode[json2.Any](content, json2.DecoderOptions{}) or { return none }
	obj := doc.as_map()
	username := (obj['username'] or { json2.Any('') }).str().trim_space()
	token := (obj['token'] or { json2.Any('') }).str()
	if username == '' || token == '' {
		return none
	}
	return RegistryAuth{
		username: username
		token:    token
	}
}

// ensure_registry_auth logs into GHCR when credentials are configured.
pub fn (c Client) ensure_registry_auth() ! {
	auth := load_registry_auth(c.data_dir) or { return }
	c.login_registry(ghcr_registry, auth.username, auth.token)!
}

fn (c Client) login_registry(registry string, username string, token string) ! {
	dir := os.join_path(c.data_dir, 'registry')
	os.mkdir_all(dir, mode: 0o700)!
	os.chmod(dir, 0o700)!
	token_path := os.join_path(dir, '.token-${os.getpid()}')
	defer {
		os.rm(token_path) or {}
	}
	os.write_file(token_path, token)!
	os.chmod(token_path, 0o600)!
	result := shell.run(.nerdctl_login, [c.nerdctl_bin, c.socket, registry, username, token_path])!
	if result.exit_code != 0 {
		return error('nerdctl login failed for ${registry}: ${result.stderr.trim_space()}')
	}
}
