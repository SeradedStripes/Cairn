# Shared variables and helpers for the CI smoke stages.
# Source this file from ci-smoke.sh instead of executing it directly.

web_addr=${CAIRN_CI_WEB_URL:-http://127.0.0.1:18081}
traefik_addr=${CAIRN_CI_TRAEFIK_URL:-http://127.0.0.1:18080}
cookie_file=${RUNNER_TEMP:-/tmp}/cairn-ci-cookies.txt
headers_file=${RUNNER_TEMP:-/tmp}/cairn-ci-headers.txt

verify_update_images() {
	containerd_socket=${CAIRN_HOST_CONTAINERD_SOCKET:-/run/containerd/containerd.sock}
	for image in "${CAIRN_IMAGE:-}" "${CAIRN_UPDATE_IMAGE:-ghcr.io/seradedstripes/cairn:latest}"; do
		if [ "$image" = '' ]; then
			continue
		fi
		entrypoint=$(sudo nerdctl --address "$containerd_socket" image inspect \
			--format '{{.Config.Entrypoint}}' "$image")
		echo "cairn integration: ${image} entrypoint is ${entrypoint}"
		case "$entrypoint" in
			*cairn-entrypoint*) ;;
			*)
				echo "cairn integration: unexpected Cairn image entrypoint: ${entrypoint}" >&2
				return 1
				;;
		esac
	done
}

wait_for_setup() {
	attempt=0
	while [ "$attempt" -lt 60 ]; do
		status=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "${web_addr}/setup" || true)
		if [ "$status" = 200 ]; then
			return 0
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	echo 'cairn integration: web setup page did not become ready' >&2
	return 1
}

wait_for_deployment() {
	app_url=$1
	attempt=0
	while [ "$attempt" -lt 120 ]; do
		body=$(curl -fsS --max-time 5 -b "$cookie_file" "${web_addr}${app_url}/deployments" || true)
		if printf '%s' "$body" | grep -q 'status succeeded'; then
			return 0
		fi
		if printf '%s' "$body" | grep -q 'status failed'; then
			echo 'cairn integration: deployment failed' >&2
			printf '%s\n' "$body" >&2
			return 1
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	echo 'cairn integration: deployment did not succeed in time' >&2
	return 1
}

# wait_for_service_update waits for the newest update deployment to succeed.
# The action cell is directly above the status cell in each deployment row.
wait_for_service_update() {
	app_url=$1
	attempt=0
	while [ "$attempt" -lt 120 ]; do
		body=$(curl -fsS --max-time 5 -b "$cookie_file" "${web_addr}${app_url}/deployments" || true)
		if printf '%s' "$body" | grep -A1 '>update</td>' | grep -q 'status succeeded'; then
			return 0
		fi
		if printf '%s' "$body" | grep -A1 '>update</td>' | grep -q 'status failed'; then
			echo 'cairn integration: service update failed' >&2
			printf '%s\n' "$body" >&2
			return 1
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	echo 'cairn integration: service update did not succeed in time' >&2
	printf '%s\n' "$body" >&2
	return 1
}

wait_for_server_update() {
	expected=$1
	attempt=0
	while [ "$attempt" -lt 120 ]; do
		if [ $((attempt % 15)) -eq 0 ]; then
			echo "cairn integration: waiting for server update status '${expected}' (${attempt}/120)"
		fi
		body=$(curl -fsS --max-time 5 -b "$cookie_file" "${web_addr}/server" 2>/dev/null || true)
		if printf '%s' "$body" | grep -q "$expected"; then
			return 0
		fi
		if printf '%s' "$body" | grep -q 'Update failed'; then
			echo 'cairn integration: server update failed' >&2
			printf '%s\n' "$body" >&2
			sudo nerdctl --address "${CAIRN_HOST_CONTAINERD_SOCKET:-/run/containerd/containerd.sock}" \
				logs cairn-update-runner >&2 || true
			return 1
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	echo "cairn integration: server update did not reach status: ${expected}" >&2
	printf '%s\n' "$body" >&2
	sudo nerdctl --address "${CAIRN_HOST_CONTAINERD_SOCKET:-/run/containerd/containerd.sock}" \
		logs cairn-update-runner >&2 || true
	return 1
}

wait_for_traefik_route() {
	attempt=0
	response_file="${RUNNER_TEMP:-/tmp}/cairn-ci-traefik-response.txt"
	headers_out="${RUNNER_TEMP:-/tmp}/cairn-ci-traefik-headers.txt"
	https_port=${TRAEFIK_HTTPS_PORT:-18443}
	last_status=''
	redirect_ok=0
	# The smoke service has HTTPS enabled, so plain HTTP must redirect.
	while [ "$attempt" -lt 30 ]; do
		last_status=$(curl -sS --max-time 5 -o "$response_file" -D "$headers_out" -w '%{http_code}' \
			-H 'Host: cairn-ci.local' "${traefik_addr}/" || true)
		if [ "$last_status" = 301 ] && grep -qi '^location: https://cairn-ci.local' "$headers_out" 2>/dev/null; then
			redirect_ok=1
			break
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	if [ "$redirect_ok" -ne 1 ]; then
		echo 'cairn integration: Traefik did not redirect HTTP to HTTPS' >&2
		echo "cairn integration: Traefik returned HTTP ${last_status}" >&2
		cat "$response_file" >&2 || true
		cat "$headers_out" >&2 || true
		echo 'cairn integration: published Traefik route:' >&2
		cat "$route_file" >&2 || true
		return 1
	fi
	attempt=0
	while [ "$attempt" -lt 30 ]; do
		tls_body=$(curl -ksS --max-time 5 --resolve "cairn-ci.local:${https_port}:127.0.0.1" \
			"https://cairn-ci.local:${https_port}/" || true)
		if printf '%s' "$tls_body" | grep -q 'Welcome to nginx'; then
			return 0
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	echo 'cairn integration: HTTPS request did not reach the candidate' >&2
	echo 'cairn integration: published Traefik route:' >&2
	cat "$route_file" >&2 || true
	backend_url=$(sed -n 's/.*"url": "\([^"]*\)".*/\1/p' "$route_file" 2>/dev/null || true)
	if [ -n "$backend_url" ]; then
		echo "cairn integration: probing backend ${backend_url}" >&2
		curl -sS --max-time 5 -w '\nHTTP %{http_code}\n' "${backend_url}/" >&2 || true
	fi
	return 1
}
