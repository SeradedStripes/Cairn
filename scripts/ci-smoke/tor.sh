# Tor stage for the CI smoke test.
# Enables Tor on the smoke service and verifies provisioning and identity persistence.

echo 'cairn integration: enabling Tor onion service'
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null \
	-X POST "${web_addr}/apps/${app_uid}/services/${service_uid}/settings" \
	--data-urlencode 'rolling=1' \
	--data-urlencode 'https=1' \
	--data-urlencode 'http_host=cairn-ci.local' \
	--data-urlencode 'http_port=80' \
	--data-urlencode 'tor=1' \
	--data-urlencode 'tor_port=80'
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null -X POST "${web_addr}${service_path}"
wait_for_deployment "/apps/${app_uid}"

attempt=0
onion_host=''
while [ "$attempt" -lt 60 ]; do
	torrc_file="${CAIRN_HOST_DATA_DIR:-/var/lib/cairn}/tor/torrc"
	if sudo test -s "$torrc_file" && sudo grep -q 'HiddenServicePort 80 ' "$torrc_file" \
		&& sudo nerdctl --address "$containerd_socket" ps --format '{{.Names}}' 2>/dev/null | grep -q 'cairn-tor'; then
		settings_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/apps/${app_uid}/settings" || true)
		onion_host=$(printf '%s' "$settings_page" | grep -oE '[a-z2-7]{56}\.onion' | head -n 1)
		if [ "$onion_host" != '' ]; then
			break
		fi
	fi
	attempt=$((attempt + 1))
	sleep 2
done
if [ "$onion_host" = '' ]; then
	echo 'cairn integration: Tor onion service was not provisioned with a hostname' >&2
	sudo cat "${CAIRN_HOST_DATA_DIR:-/var/lib/cairn}/tor/torrc" >&2 || true
	sudo nerdctl --address "$containerd_socket" ps -a >&2 || true
	sudo nerdctl --address "$containerd_socket" logs cairn-tor >&2 || true
	exit 1
fi
echo "cairn integration: onion hostname is ${onion_host}"

echo 'cairn integration: redeploying to verify onion identity persistence'
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null -X POST "${web_addr}${service_path}"
wait_for_deployment "/apps/${app_uid}"
sleep 5
settings_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/apps/${app_uid}/settings")
if ! printf '%s' "$settings_page" | grep -q "${onion_host}"; then
	echo 'cairn integration: onion hostname changed across redeployment' >&2
	exit 1
fi
