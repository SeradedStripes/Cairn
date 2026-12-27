# Update stage for the CI smoke test.
# Verifies the Cairn-only image update leaves Traefik untouched and still routing.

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

echo 'cairn integration: exposing Cairn through Traefik'
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null -X POST "${web_addr}/server/traefik-expose" \
	--data-urlencode 'enabled=1' --data-urlencode 'url=cairn-self.local'
self_file="${RUNNER_TEMP:-/tmp}/cairn-ci-self.html"
self_status=''
attempt=0
while [ "$attempt" -lt 30 ]; do
	self_status=$(curl -sS --max-time 5 -o "$self_file" -w '%{http_code}' \
		-H 'Host: cairn-self.local' "${traefik_addr}/login" || true)
	if [ "$self_status" = 200 ] && grep -q 'Sign in' "$self_file"; then
		break
	fi
	attempt=$((attempt + 1))
	sleep 1
done
if [ "$self_status" != 200 ] || ! grep -q 'Sign in' "$self_file"; then
	echo "cairn integration: Cairn was not reachable through Traefik (HTTP ${self_status})" >&2
	cat "$self_file" >&2 || true
	exit 1
fi
# The direct address must stay available while exposed.
if ! curl -fsS --max-time 5 -b "$cookie_file" "${web_addr}/server/access" | grep -q 'Serve through Traefik'; then
	echo 'cairn integration: direct Cairn address stopped working after Traefik exposure' >&2
	exit 1
fi

echo 'Cairn server update, containerd, and Traefik integration passed.'
