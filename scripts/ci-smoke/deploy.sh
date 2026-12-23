# Deploy stage for the CI smoke test.
# Creates the app, deploys its rolling service, and verifies the Traefik route.

# env_file is included on purpose: Cairn strips it and owns env vars
# through the Environment editor, so a stale reference must not fail deploys.
app_compose='services:
  web:
    image: nginx:alpine
    env_file:
      - .env
    expose:
      - "80"
    labels:
      traefik.http.routers.web.rule: "Host(`cairn-ci.local`)"
      traefik.http.routers.web.entrypoints: web'
curl -sS --max-time 10 -b "$cookie_file" -D "$headers_file" -o /dev/null \
	-X POST "${web_addr}/apps" \
	--data-urlencode 'name=ci-smoke' \
	--data-urlencode "compose=${app_compose}"
app_location=$(awk 'tolower($1) == "location:" { gsub("\r", ""); print $2 }' "$headers_file" | tail -n 1)
app_uid=${app_location##*/}
if [ "$app_uid" = "$app_location" ] || [ "$app_uid" = '' ]; then
	echo 'cairn integration: app creation did not redirect to an app' >&2
	exit 1
fi

app_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/apps/${app_uid}")
service_path=$(printf '%s' "$app_page" | grep -oE "/apps/${app_uid}/services/[a-z0-9]{26}/deploy" | head -n 1)
service_uid=$(printf '%s' "$service_path" | sed -E 's#^.*/services/([^/]+)/deploy$#\1#')
if [ "$service_path" = '' ] || [ "$service_uid" = '' ]; then
	echo 'cairn integration: service was not rendered on the app page' >&2
	exit 1
fi

# Service routing is configured per service, not on the app settings form.
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null \
	-X POST "${web_addr}/apps/${app_uid}/services/${service_uid}/settings" \
	--data-urlencode 'rolling=1' \
	--data-urlencode 'https=1' \
	--data-urlencode 'http_host=cairn-ci.local' \
	--data-urlencode 'http_port=80'

app_page=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/apps/${app_uid}")
if ! printf '%s' "$app_page" | grep -q '<td>yes</td>'; then
	echo 'cairn integration: detected service was not created with rolling release on' >&2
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

echo 'cairn integration: pulling the latest service image and redeploying'
curl -sS --max-time 10 -b "$cookie_file" -o /dev/null -X POST "${web_addr}/apps/${app_uid}/services/${service_uid}/update"
wait_for_service_update "/apps/${app_uid}"

echo 'cairn integration: exercising the API deploy endpoint'
token_page=$(curl -fsS --max-time 10 -b "$cookie_file" -X POST "${web_addr}/api/tokens" \
	--data-urlencode 'name=ci' --data-urlencode 'resource-deploy=1')
api_token=$(printf '%s' "$token_page" | grep -oE 'cairn_[a-z0-9]+' | head -n 1)
if [ -z "$api_token" ]; then
	echo 'cairn integration: API token was not created' >&2
	exit 1
fi
api_response=$(curl -fsS --max-time 10 -H "Authorization: Bearer ${api_token}" \
	-d "service_uid=${service_uid}" -d 'repull=true' "${web_addr}/api/deploy")
if ! printf '%s' "$api_response" | grep -q '"action":"update"'; then
	echo "cairn integration: API deploy did not queue an update: ${api_response}" >&2
	exit 1
fi
api_denied=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' \
	-d "service_uid=${service_uid}" "${web_addr}/api/deploy")
if [ "$api_denied" != 401 ]; then
	echo "cairn integration: API deploy without a token returned ${api_denied}, expected 401" >&2
	exit 1
fi
wait_for_traefik_route

