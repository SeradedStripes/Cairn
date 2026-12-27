# Setup stage for the CI smoke test.
# Creates the admin account and configures LetsEncrypt email and a custom entrypoint.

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
server_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/server/routing")
if ! printf '%s' "$server_page" | grep -q 'ci-udp' \
	|| ! printf '%s' "$server_page" | grep -q ':5353/udp'; then
	echo 'cairn integration: custom entrypoint was not listed on the server routing page' >&2
	exit 1
fi

