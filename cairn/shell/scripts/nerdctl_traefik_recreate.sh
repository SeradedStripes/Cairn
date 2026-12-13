#!/bin/sh
set -eu

nerdctl_bin=$1
socket=$2
compose_file=$3
ports_override=$4
compose_env=$5

if [ -f "$compose_env" ]; then
	set -a
	. "$compose_env"
	set +a
fi

# Blue/green Traefik replacement:
# start the next container with host networking,
# wait until it serves, drain the old one, then promote the next by rename.
# Both bind the same entrypoint ports with reusePort on the host.
# Installs whose Traefik container is not on the host network yet
# fall back to a sequential Compose recreate.

cleanup_next() {
	"$nerdctl_bin" --address "$socket" rm --force cairn-traefik-next >/dev/null 2>&1 || true
}

compose_up_traefik() {
	exec "$nerdctl_bin" --address "$socket" compose --project-name cairn \
		-f "$compose_file" -f "$ports_override" up -d --force-recreate --pull never traefik
}

if ! "$nerdctl_bin" --address "$socket" inspect cairn-traefik >/dev/null 2>&1; then
	if "$nerdctl_bin" --address "$socket" inspect cairn-traefik-next >/dev/null 2>&1; then
		# A previous attempt stopped the old container but did not promote the next one.
		exec "$nerdctl_bin" --address "$socket" rename cairn-traefik-next cairn-traefik
	fi
	compose_up_traefik
fi

network_mode=$("$nerdctl_bin" --address "$socket" inspect \
	--format '{{.HostConfig.NetworkMode}}' cairn-traefik 2>/dev/null || true)
if [ "$network_mode" != host ]; then
	compose_up_traefik
fi

cleanup_next
trap cleanup_next EXIT

"$nerdctl_bin" --address "$socket" run --detach \
	--name cairn-traefik-next \
	--pull never \
	--net host \
	--restart unless-stopped \
	--volume "${TRAEFIK_CONFIG}:/etc/traefik/traefik.yml:ro" \
	--volume "${CAIRN_DATA_DIR}/traefik/dynamic:/var/lib/cairn/traefik/dynamic:ro" \
	--volume "${CAIRN_DATA_DIR}/traefik:/etc/traefik/state" \
	--label com.docker.compose.project=cairn \
	--label com.docker.compose.service=traefik \
	--label com.docker.compose.container-number=1 \
	"${TRAEFIK_IMAGE}"

attempt=0
ready=false
while [ "$attempt" -lt 60 ]; do
	if "$nerdctl_bin" --address "$socket" logs cairn-traefik-next 2>/dev/null \
		| grep -q 'Starting provider aggregator'; then
		ready=true
		break
	fi
	attempt=$((attempt + 1))
	sleep 1
done
if [ "$ready" != true ]; then
	echo 'cairn-traefik-next did not become ready' >&2
	exit 1
fi

"$nerdctl_bin" --address "$socket" stop --time 45 cairn-traefik
"$nerdctl_bin" --address "$socket" rm cairn-traefik
trap - EXIT
exec "$nerdctl_bin" --address "$socket" rename cairn-traefik-next cairn-traefik
