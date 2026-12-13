#!/bin/sh
set -eu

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
	last_status=''
	while [ "$attempt" -lt 30 ]; do
		last_status=$(curl -sS --max-time 5 -o "$response_file" -w '%{http_code}' \
			-H 'Host: cairn-ci.local' "${traefik_addr}/" || true)
		body=$(cat "$response_file" 2>/dev/null || true)
		if printf '%s' "$body" | grep -q 'Welcome to nginx'; then
			return 0
		fi
		attempt=$((attempt + 1))
		sleep 1
	done
	echo 'cairn integration: Traefik did not route to the candidate' >&2
	echo "cairn integration: Traefik returned HTTP ${last_status}" >&2
	cat "$response_file" >&2 || true
	echo 'cairn integration: published Traefik route:' >&2
	cat "$route_file" >&2 || true
	backend_url=$(sed -n 's/.*"url": "\([^"]*\)".*/\1/p' "$route_file" 2>/dev/null || true)
	if [ -n "$backend_url" ]; then
		echo "cairn integration: probing backend ${backend_url}" >&2
		curl -sS --max-time 5 -w '\nHTTP %{http_code}\n' "${backend_url}/" >&2 || true
	fi
	return 1
}

verify_update_images
wait_for_setup
curl -sS --max-time 10 -c "$cookie_file" -b "$cookie_file" -D "$headers_file" -o /dev/null \
	-X POST "${web_addr}/setup" \
	--data-urlencode 'username=ciadmin' \
	--data-urlencode 'password=ci-password-123' \
	--data-urlencode 'confirm=ci-password-123'

server_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/server")
if ! printf '%s' "$server_page" | grep -q '<h1>Server</h1>' \
	|| ! printf '%s' "$server_page" | grep -q 'CPU average'; then
	echo 'cairn integration: server page did not render its runtime metrics' >&2
	exit 1
fi

curl -sS --max-time 10 -b "$cookie_file" -o /dev/null \
	-X POST "${web_addr}/server/letsencrypt-email" \
	--data-urlencode 'email=ci-admin@example.test'

curl -sS --max-time 10 -b "$cookie_file" -o /dev/null \
	-X POST "${web_addr}/server/entrypoints" \
	--data-urlencode 'name=ci-udp' \
	--data-urlencode 'port=5353' \
	--data-urlencode 'protocol=udp'
server_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/server")
if ! printf '%s' "$server_page" | grep -q 'ci-udp' \
	|| ! printf '%s' "$server_page" | grep -q ':5353/udp'; then
	echo 'cairn integration: custom entrypoint was not listed on the server page' >&2
	exit 1
fi

app_compose='services:
  web:
    image: nginx:alpine
    expose:
      - "80"
    labels:
      traefik.http.routers.web.rule: "Host(`cairn-ci.local`)"
      traefik.http.routers.web.entrypoints: web'
curl -sS --max-time 10 -b "$cookie_file" -D "$headers_file" -o /dev/null \
	-X POST "${web_addr}/apps" \
	--data-urlencode 'name=ci-smoke' \
	--data-urlencode "compose=${app_compose}" \
	--data-urlencode 'rolling_web=1'
app_location=$(awk 'tolower($1) == "location:" { gsub("\r", ""); print $2 }' "$headers_file" | tail -n 1)
app_uid=${app_location##*/}
if [ "$app_uid" = "$app_location" ] || [ "$app_uid" = '' ]; then
	echo 'cairn integration: app creation did not redirect to an app' >&2
	exit 1
fi

curl -sS --max-time 10 -b "$cookie_file" -o /dev/null \
	-X POST "${web_addr}/apps/${app_uid}/settings" \
	--data-urlencode 'name=ci-smoke' \
	--data-urlencode "compose=${app_compose}" \
	--data-urlencode 'rolling_web=1' \
	--data-urlencode 'https_web=1' \
	--data-urlencode 'http_host_web=cairn-ci.local' \
	--data-urlencode 'http_port_web=80'

app_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/apps/${app_uid}")
if ! printf '%s' "$app_page" | grep -q '<td>yes</td>'; then
	echo 'cairn integration: detected service was not created with rolling release on' >&2
	exit 1
fi
service_path=$(printf '%s' "$app_page" | grep -oE "/apps/${app_uid}/services/[a-z0-9]{26}/deploy" | head -n 1)
service_uid=$(printf '%s' "$service_path" | sed -E 's#^.*/services/([^/]+)/deploy$#\1#')
if [ "$service_path" = '' ] || [ "$service_uid" = '' ]; then
	echo 'cairn integration: service was not rendered on the app page' >&2
	exit 1
fi

curl -sS --max-time 10 -b "$cookie_file" -o /dev/null -X POST "${web_addr}${service_path}"
wait_for_deployment "/apps/${app_uid}"
route_file="${CAIRN_HOST_DATA_DIR:-/var/lib/cairn}/traefik/dynamic/cairn-${service_uid}.yaml"
if [ ! -s "$route_file" ]; then
	echo "cairn integration: Traefik route file was not created: ${route_file}" >&2
	exit 1
fi
if ! grep -q 'websecure' "$route_file" || ! grep -q 'letsencrypt' "$route_file"; then
	echo 'cairn integration: Traefik route file has no HTTPS LetsEncrypt router' >&2
	exit 1
fi
wait_for_traefik_route

containerd_socket=${CAIRN_HOST_CONTAINERD_SOCKET:-/run/containerd/containerd.sock}
traefik_id_before=''
traefik_stable=0
traefik_attempt=0
while [ "$traefik_attempt" -lt 30 ]; do
	current_traefik_id=$(sudo nerdctl --address "$containerd_socket" inspect \
		--format '{{.Id}}' cairn-traefik 2>/dev/null || true)
	if [ -n "$current_traefik_id" ] && [ "$current_traefik_id" = "$traefik_id_before" ]; then
		traefik_stable=$((traefik_stable + 1))
		if [ "$traefik_stable" -ge 3 ]; then
			break
		fi
	else
		traefik_id_before=$current_traefik_id
		traefik_stable=0
	fi
	traefik_attempt=$((traefik_attempt + 1))
	sleep 2
done
echo 'cairn integration: checking for a newer Cairn image'
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null -X POST "${web_addr}/server/check-update"
wait_for_server_update 'A newer Cairn image is available.'
echo 'cairn integration: starting Cairn-only image update'
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null -X POST "${web_addr}/server/update"
wait_for_server_update 'Cairn updated successfully.'
traefik_id_after=$(sudo nerdctl --address "$containerd_socket" inspect --format '{{.Id}}' cairn-traefik)
if [ "$traefik_id_before" != "$traefik_id_after" ]; then
	echo 'cairn integration: Cairn update unexpectedly recreated Traefik' >&2
	sudo nerdctl --address "$containerd_socket" logs cairn 2>/dev/null \
		| grep -i 'traefik sync' >&2 || true
	sudo nerdctl --address "$containerd_socket" logs cairn-update-runner 2>/dev/null \
		| grep -i 'recreating Traefik' >&2 || true
	exit 1
fi
wait_for_traefik_route

echo 'Cairn server update, containerd, and Traefik integration passed.'
