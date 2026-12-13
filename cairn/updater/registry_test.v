module updater

import net.http

const test_index_body = '{"schemaVersion":2,"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[{"mediaType":"application/vnd.oci.image.manifest.v1+json","digest":"sha256:platform-arm64","platform":{"os":"linux","architecture":"arm64"}},{"mediaType":"application/vnd.oci.image.manifest.v1+json","digest":"sha256:platform-amd64","platform":{"os":"linux","architecture":"amd64"}}]}'
const test_manifest_body = '{"schemaVersion":2,"mediaType":"application/vnd.oci.image.manifest.v1+json","config":{"mediaType":"application/vnd.oci.image.config.v1+json","digest":"sha256:config","size":128}}'
const test_config_body = '{"architecture":"amd64","os":"linux","config":{"labels":{"org.opencontainers.image.version":"v0.0.9"}}}'

struct TestRegistryHandler {}

fn (handler TestRegistryHandler) handle(req http.Request) http.Response {
	if req.url.starts_with('/token') {
		return http.new_response(status: .ok, body: '{"token":"secret"}')
	}
	authorization := req.header.get(.authorization) or { '' }
	if authorization != 'Bearer secret' {
		mut response := http.new_response(status: .unauthorized)
		response.header.add(.www_authenticate, 'Bearer realm="http://${req.host}/token",service="registry.test",scope="repository:team/app:pull"')
		return response
	}
	return match req.url {
		'/v2/team/app/manifests/latest' { http.new_response(status: .ok, body: test_index_body) }
		'/v2/team/app/manifests/sha256:platform-amd64' {
			http.new_response(status: .ok, body: test_manifest_body)
		}
		'/v2/team/app/blobs/sha256:config' {
			http.new_response(status: .ok, body: test_config_body)
		}
		else { http.new_response(status: .not_found) }
	}
}

fn test_parse_image_reference() {
	reference := parse_image_reference('ghcr.io/seradedstripes/cairn:latest')!
	assert reference.registry == 'ghcr.io'
	assert reference.repository == 'seradedstripes/cairn'
	assert reference.tag == 'latest'
	assert reference.digest == ''
	assert reference.remote

	untagged := parse_image_reference('ghcr.io/seradedstripes/cairn')!
	assert untagged.tag == 'latest'

	local := parse_image_reference('cairn:update-ci')!
	assert local.registry == 'registry-1.docker.io'
	assert local.repository == 'library/cairn'
	assert local.tag == 'update-ci'
	assert !local.remote

	pinned := parse_image_reference('localhost:5000/team/app@sha256:abc')!
	assert pinned.registry == 'localhost:5000'
	assert pinned.repository == 'team/app'
	assert pinned.digest == 'sha256:abc'
	assert pinned.tag == ''
	assert pinned.remote

	parse_image_reference('') or {
		assert err.str().contains('empty')
		return
	}
	assert false, 'expected an empty image reference to be rejected'
}

fn test_select_platform_manifest() {
	manifest := select_platform_manifest(test_index_body, 'linux', 'amd64')!
	assert manifest.digest == 'sha256:platform-amd64'
	select_platform_manifest(test_index_body, 'linux', 'arm64')!
	select_platform_manifest(test_index_body, 'linux', '386') or {
		assert err.str().contains('does not include')
		return
	}
	assert false, 'expected a missing platform to be rejected'
}

fn test_parse_bearer_challenge() {
	challenge := parse_bearer_challenge('Bearer realm="https://ghcr.io/token",service="ghcr.io",scope="repository:seradedstripes/cairn:pull"')!
	assert challenge.realm == 'https://ghcr.io/token'
	assert challenge.service == 'ghcr.io'
	assert challenge.scope == 'repository:seradedstripes/cairn:pull'

	parse_bearer_challenge('Basic realm="registry"') or {
		assert err.str().contains('bearer')
		return
	}
	assert false, 'expected basic authentication to be rejected'
}

fn test_image_config_version() {
	assert image_config_version(test_config_body) == 'v0.0.9'
	assert image_config_version('{"Config":{"Labels":{"org.opencontainers.image.version":"v1.0.0"}}}') == 'v1.0.0'
	assert image_config_version('{}') == ''
}

fn test_registry_image_reads_metadata_with_bearer_auth() {
	mut server := &http.Server{
		addr:                 '127.0.0.1:0'
		handler:              TestRegistryHandler{}
		show_startup_message: false
	}
	serve_thread := spawn server.listen_and_serve()
	server.wait_till_running()!
	defer {
		server.close()
		serve_thread.wait()
	}
	reference := parse_image_reference('registry.test/team/app:latest')!
	image := registry_image_at('http://${server.addr}', reference, 'linux', 'amd64')!
	assert image.digest == 'sha256:platform-amd64'
	assert image.config_digest == 'sha256:config'
	assert image.version == 'v0.0.9'
}
