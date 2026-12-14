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

# Blue/green Traefik replacement starts the next container with host networking and waits until it serves.
# The old container then drains gracefully and the next container is promoted by rename.
# Both containers bind the same entrypoint ports with reusePort on the host.
# Installs whose Traefik container is not on the host network yet fall back to a sequential Compose recreate.
# A lock directory on the shared data volume serializes this against the update helper's blue/green path.

lock_dir="${CAIRN_DATA_DIR:-/var/lib/cairn}/.traefik-recreate.lock"
mkdir -p "$(dirname "$lock_dir")" 2>/dev/null || true
if [ ! -d "$(dirname "$lock_dir")" ]; then
	lock_dir="${TMPDIR:-/tmp}/cairn-traefik-recreate.lock"
fi

release_lock() {
	rmdir "$lock_dir" 2>/dev/null || true
}

acquire_lock() {
	attempt=0
	while ! mkdir "$lock_dir" 2>/dev/null; do
		attempt=$((attempt + 1))
		if [ "$attempt" -ge 180 ]; then
			rm -rf "$lock_dir"
			mkdir "$lock_dir" 2>/dev/null || return 1
			return 0
		fi
		sleep 1
	done
}

acquire_lock || exit 1
trap release_lock EXIT

cleanup_next() {
	"$nerdctl_bin" --address "$socket" rm --force cairn-traefik-next >/dev/null 2>&1 || true
}

compose_up_traefik() {
	release_lock
	exec "$nerdctl_bin" --address "$socket" compose --project-name cairn \
		-f "$compose_file" -f "$ports_override" up -d --force-recreate --pull never traefik
}

if ! "$nerdctl_bin" --address "$socket" inspect cairn-traefik >/dev/null 2>&1; then
	if "$nerdctl_bin" --address "$socket" inspect cairn-traefik-next >/dev/null 2>&1; then
		# A previous attempt stopped the old container but did not promote the next one.
		release_lock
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
trap 'cleanup_next; release_lock' EXIT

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
release_lock
exec "$nerdctl_bin" --address "$socket" rename cairn-traefik-next cairn-traefik
