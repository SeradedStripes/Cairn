module updater

import crypto.sha256
import net.http
import net.urllib
import time
import x.json2

const registry_timeout = 15 * time.second
const registry_accept = 'application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json'
const registry_manifest_accept = 'application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json'
const registry_config_accept = 'application/vnd.oci.image.config.v1+json, application/vnd.docker.container.image.v1+json'

struct ImageReference {
	registry   string
	repository string
	tag        string
	digest     string
	remote     bool
}

struct RegistryImage {
	digest        string
	config_digest string
	version       string
}

struct RegistryAuth {
mut:
	token string
}

struct BearerChallenge {
	realm   string
	service string
	scope   string
}

struct PlatformManifest {
	digest string
}

fn parse_image_reference(image string) !ImageReference {
	mut reference := image.trim_space()
	if reference == '' {
		return error('image reference is empty')
	}
	mut digest := ''
	if at := reference.index('@') {
		digest = reference[at + 1..].trim_space()
		reference = reference[..at]
		if digest == '' {
			return error('image reference has an empty digest')
		}
	}
	mut tag := ''
	slash := reference.last_index('/') or { -1 }
	colon := reference.last_index(':') or { -1 }
	if colon > slash {
		tag = reference[colon + 1..].trim_space()
		reference = reference[..colon]
		if tag == '' {
			return error('image reference has an empty tag')
		}
	}
	mut registry := ''
	mut repository := reference
	mut remote := false
	if first_slash := reference.index('/') {
		first := reference[..first_slash]
		if first.contains('.') || first.contains(':') || first == 'localhost' {
			registry = first
			repository = reference[first_slash + 1..]
			remote = true
		}
	}
	if registry == '' {
		registry = 'docker.io'
	}
	if registry == 'docker.io' {
		registry = 'registry-1.docker.io'
		if !repository.contains('/') {
			repository = 'library/${repository}'
		}
	}
	if repository == '' {
		return error('image reference has an empty repository')
	}
	if tag == '' && digest == '' {
		tag = 'latest'
	}
	return ImageReference{
		registry:   registry
		repository: repository
		tag:        tag
		digest:     digest
		remote:     remote
	}
}

fn host_platform() (string, string) {
	mut os_name := 'linux'
	$if windows {
		os_name = 'windows'
	}
	$if macos {
		os_name = 'darwin'
	}
	mut arch := 'amd64'
	$if arm64 {
		arch = 'arm64'
	}
	$if arm32 {
		arch = 'arm'
	}
	$if i386 {
		arch = '386'
	}
	return os_name, arch
}

fn registry_image(image string, os_name string, arch string) !RegistryImage {
	reference := parse_image_reference(image)!
	return registry_image_at('https://${reference.registry}', reference, os_name, arch)
}

fn registry_image_at(base string, reference ImageReference, os_name string, arch string) !RegistryImage {
	mut auth := RegistryAuth{}
	reference_name := if reference.digest != '' { reference.digest } else { reference.tag }
	manifest_url := '${base}/v2/${reference.repository}/manifests/${reference_name}'
	manifest_response := registry_get(manifest_url, registry_accept, mut auth)!
	if manifest_response.status_code != 200 {
		return error('registry manifest request failed with HTTP ${manifest_response.status_code}')
	}
	mut digest := content_digest(manifest_response)
	mut manifest_body := manifest_response.body
	if is_image_index(manifest_body) {
		selected := select_platform_manifest(manifest_body, os_name, arch)!
		digest = selected.digest
		selected_url := '${base}/v2/${reference.repository}/manifests/${selected.digest}'
		selected_response := registry_get(selected_url, registry_manifest_accept, mut auth)!
		if selected_response.status_code != 200 {
			return error('registry image manifest request failed with HTTP ${selected_response.status_code}')
		}
		manifest_body = selected_response.body
	}
	config_digest := manifest_config_digest(manifest_body)!
	config_url := '${base}/v2/${reference.repository}/blobs/${config_digest}'
	config_response := registry_get(config_url, registry_config_accept, mut auth)!
	if config_response.status_code != 200 {
		return error('registry image config request failed with HTTP ${config_response.status_code}')
	}
	return RegistryImage{
		digest:        digest
		config_digest: config_digest
		version:       image_config_version(config_response.body)
	}
}

fn registry_get(url string, accept string, mut auth RegistryAuth) !http.Response {
	mut response := registry_request(url, accept, auth.token)!
	if response.status_code != 401 {
		return response
	}
	challenge_value := response.header.get(.www_authenticate) or {
		return error('registry requested authentication without a challenge')
	}
	challenge := parse_bearer_challenge(challenge_value)!
	auth.token = fetch_bearer_token(challenge)!
	return registry_request(url, accept, auth.token)!
}

fn registry_request(url string, accept string, token string) !http.Response {
	mut header := http.new_header()
	header.add(.accept, accept)
	if token != '' {
		header.add(.authorization, 'Bearer ${token}')
	}
	return http.fetch(
		url:           url
		method:        .get
		header:        header
		read_timeout:  registry_timeout
		write_timeout: registry_timeout
	)!
}

fn fetch_bearer_token(challenge BearerChallenge) !string {
	mut url := challenge.realm
	mut query := []string{}
	if challenge.service != '' {
		query << 'service=${urllib.query_escape(challenge.service)}'
	}
	if challenge.scope != '' {
		query << 'scope=${urllib.query_escape(challenge.scope)}'
	}
	if query.len > 0 {
		separator := if url.contains('?') { '&' } else { '?' }
		url = '${url}${separator}${query.join('&')}'
	}
	response := registry_request(url, registry_accept, '')!
	if response.status_code != 200 {
		return error('registry token request failed with HTTP ${response.status_code}')
	}
	document := json2.decode[json2.Any](response.body, json2.DecoderOptions{})!
	root := document.as_map()
	token := (root['token'] or { json2.Any('') }).str()
	if token != '' {
		return token
	}
	access_token := (root['access_token'] or { json2.Any('') }).str()
	if access_token != '' {
		return access_token
	}
	return error('registry token response did not include a token')
}

fn parse_bearer_challenge(value string) !BearerChallenge {
	mut text := value.trim_space()
	if !text.to_lower().starts_with('bearer') {
		return error('registry did not offer bearer authentication')
	}
	text = text['bearer'.len..].trim_space()
	params := auth_params(text)
	realm := params['realm'] or { '' }
	if realm == '' {
		return error('registry bearer challenge is missing a realm')
	}
	return BearerChallenge{
		realm:   realm
		service: params['service'] or { '' }
		scope:   params['scope'] or { '' }
	}
}

fn auth_params(value string) map[string]string {
	mut params := map[string]string{}
	mut current := ''
	mut quoted := false
	for ch in value {
		if ch == `"` {
			quoted = !quoted
			current += ch.ascii_str()
		} else if ch == `,` && !quoted {
			add_auth_param(mut params, current)
			current = ''
		} else {
			current += ch.ascii_str()
		}
	}
	add_auth_param(mut params, current)
	return params
}

fn add_auth_param(mut params map[string]string, value string) {
	part := value.trim_space()
	if part == '' {
		return
	}
	equals := part.index('=') or { return }
	key := part[..equals].trim_space().to_lower()
	mut param_value := part[equals + 1..].trim_space()
	if param_value.len >= 2 && param_value[0] == `"` && param_value[param_value.len - 1] == `"` {
		param_value = param_value[1..param_value.len - 1]
	}
	if key != '' {
		params[key] = param_value
	}
}

fn is_image_index(body string) bool {
	document := json2.decode[json2.Any](body, json2.DecoderOptions{}) or { return false }
	manifests := document.as_map()['manifests'] or { json2.null }
	return manifests is []json2.Any
}

fn select_platform_manifest(body string, os_name string, arch string) !PlatformManifest {
	document := json2.decode[json2.Any](body, json2.DecoderOptions{})!
	manifests := document.as_map()['manifests'] or { json2.null }
	if manifests is []json2.Any {
		for entry in manifests {
			descriptor := entry.as_map()
			platform := (descriptor['platform'] or { json2.null }).as_map()
			entry_os := (platform['os'] or { json2.Any('') }).str()
			entry_arch := (platform['architecture'] or { json2.Any('') }).str()
			if entry_os == os_name && entry_arch == arch {
				digest := (descriptor['digest'] or { json2.Any('') }).str()
				if digest == '' {
					return error('the ${os_name}/${arch} image manifest has no digest')
				}
				return PlatformManifest{
					digest: digest
				}
			}
		}
		return error('the image index does not include a ${os_name}/${arch} manifest')
	}
	return error('the registry response is not an image index')
}

fn manifest_config_digest(body string) !string {
	document := json2.decode[json2.Any](body, json2.DecoderOptions{})!
	config := (document.as_map()['config'] or { json2.null }).as_map()
	digest := (config['digest'] or { json2.Any('') }).str()
	if digest == '' {
		return error('the image manifest does not include a config digest')
	}
	return digest
}

fn image_config_version(body string) string {
	document := json2.decode[json2.Any](body, json2.DecoderOptions{}) or { return '' }
	root := document.as_map()
	config := (root['config'] or { root['Config'] or { json2.null } }).as_map()
	labels := (config['labels'] or { config['Labels'] or { json2.null } }).as_map()
	version := (labels['org.opencontainers.image.version'] or { json2.Any('') }).str()
	if version == '' || version == '<nil>' {
		return ''
	}
	return version
}

fn content_digest(response http.Response) string {
	digest := response.header.get_custom('Docker-Content-Digest') or { '' }
	if digest != '' {
		return digest.trim_space()
	}
	return 'sha256:${sha256.hexhash(response.body)}'
}
