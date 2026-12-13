#!/bin/sh
set -eu

action=$1
state_file=$2
current_version=$3
web_port=$4
job_id=$5
nerdctl=${CAIRN_UPDATE_NERDCTL_BIN:-}
socket=${CAIRN_UPDATE_CONTAINERD_SOCKET:-/run/containerd/containerd.sock}
compose_file=${CAIRN_UPDATE_COMPOSE_FILE:-/etc/cairn/compose.yaml}
compose_env=${CAIRN_UPDATE_COMPOSE_ENV:-/etc/cairn/compose.env}
latest_image=${CAIRN_UPDATE_IMAGE:-ghcr.io/seradedstripes/cairn:latest}
pull_policy=${CAIRN_UPDATE_PULL_POLICY:-always}

load_compose_env() {
	while IFS='=' read -r key value || [ -n "$key" ]; do
		case "$key" in
			CONTAINERD_SOCKET | CAIRN_DATA_DIR | CAIRN_CONFIG | CAIRN_COMPOSE_FILE | CAIRN_COMPOSE_ENV | TRAEFIK_CONFIG | NERDCTL_DATA_DIR | CONTAINERD_ROOT_DIR | NERDCTL_BIN | CNI_BIN_DIR | CNI_CONF_DIR | CNI_DATA_DIR | CAIRN_WEB_PORT | CAIRN_PULL_POLICY | CAIRN_UPDATE_IMAGE | CAIRN_UPDATE_PULL_POLICY | TRAEFIK_HTTP_PORT | TRAEFIK_HTTPS_PORT | CAIRN_IMAGE | TRAEFIK_IMAGE)
				export "$key=$value"
				;;
		esac
	done < "$compose_env"
}

write_state() {
	status=$1
	available_version=$2
	message=$3
	tmp_file="${state_file}.new-${job_id}"
	printf '%s\n%s\n%s\n%s\n' "$status" "$current_version" "$available_version" "$message" > "$tmp_file"
	chmod 0600 "$tmp_file"
	mv "$tmp_file" "$state_file"
}

flatten_error() {
	printf '%s' "$1" | tr '\n' ' ' | cut -c 1-240
}

persist_image() {
	image=$1
	tmp_file="${state_file}.compose-env-${job_id}"
	awk -v image="$image" '
		/^CAIRN_IMAGE=/ { print "CAIRN_IMAGE=" image; updated = 1; next }
		{ print }
		END { if (!updated) print "CAIRN_IMAGE=" image }
	' "$compose_env" > "$tmp_file"
	cat "$tmp_file" > "$compose_env"
	rm -f "$tmp_file"
}

wait_for_web() {
	wait_attempts=$1
	wait_attempt=0
	while [ "$wait_attempt" -lt "$wait_attempts" ]; do
		container_status=$("$nerdctl" --address "$socket" inspect \
			--format '{{.State.Status}}' cairn 2>/dev/null || true)
		http_status=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' \
			"http://127.0.0.1:${web_port}/" || true)
		if [ "$container_status" = running ] \
			&& { [ "$http_status" = 200 ] || [ "$http_status" = 303 ]; }; then
			return 0
		fi
		wait_attempt=$((wait_attempt + 1))
		sleep 1
	done
	return 1
}

rollback_update() {
	reason=$1
	echo "cairn update failed: ${reason}. Restoring the previous image." >&2
	if rollback_output=$(CAIRN_IMAGE="$rollback_image" "$nerdctl" --address "$socket" compose \
		--project-name cairn -f "$compose_file" up \
		--detach --force-recreate --pull never cairn 2>&1); then
		:
	else
		printf '%s\n' "$rollback_output" >&2
		message=$(flatten_error "$rollback_output")
		write_state failed "$latest_version" "Automatic rollback could not start: ${message}"
		exit 1
	fi
	if wait_for_web 60; then
		persist_image "$rollback_image"
		write_state failed "$latest_version" 'Update failed. The previous Cairn image was restored.'
	else
		write_state failed "$latest_version" 'Update and rollback failed. Check nerdctl logs.'
	fi
	exit 1
}

image_version() {
	version=$("$nerdctl" --address "$socket" image inspect \
		--format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$1" 2>/dev/null || true)
	if [ -n "$version" ]; then
		printf '%s' "$version"
	else
		printf '%s' 'latest'
	fi
}

if [ "$action" != check ] && [ "$action" != update ]; then
	write_state failed '' 'Unsupported update operation.'
	exit 2
fi

if [ ! -f "$compose_file" ] || [ ! -f "$compose_env" ]; then
	write_state failed '' 'Saved install configuration is missing.'
	exit 1
fi
load_compose_env
if [ "$nerdctl" = '' ]; then
	nerdctl=${NERDCTL_BIN:-}
fi
if [ "$nerdctl" = '' ]; then
	write_state failed '' 'Host nerdctl binary path is missing from the saved install configuration.'
	exit 1
fi

write_state checking '' 'Checking the latest published Cairn image.'
current_image_id=$("$nerdctl" --address "$socket" inspect --format '{{.Image}}' cairn) || {
	write_state failed '' 'Could not inspect the running Cairn image.'
	exit 1
}
case "$pull_policy" in
	always)
		CAIRN_IMAGE="$latest_image" "$nerdctl" --address "$socket" compose \
			--project-name cairn -f "$compose_file" pull cairn || {
			write_state failed '' 'Could not pull the latest Cairn image.'
			exit 1
		}
		;;
	never)
		;;
	*)
		write_state failed '' 'Unsupported Cairn update pull policy.'
		exit 1
		;;
esac
latest_image_id=$("$nerdctl" --address "$socket" image inspect --format '{{.Id}}' "$latest_image") || {
	write_state failed '' 'Could not inspect the latest Cairn image.'
	exit 1
}
latest_version=$(image_version "$latest_image")

if [ "$current_image_id" = "$latest_image_id" ]; then
	write_state up_to_date "$latest_version" 'Cairn is already using the latest image.'
	exit 0
fi

if [ "$action" = check ]; then
	write_state available "$latest_version" 'A newer Cairn image is available.'
	exit 0
fi

rollback_image="cairn-rollback:${job_id}"
"$nerdctl" --address "$socket" tag "$current_image_id" "$rollback_image" || {
	write_state failed "$latest_version" 'Could not preserve the previous Cairn image for rollback.'
	exit 1
}
write_state updating "$latest_version" 'Updating Cairn and its bundled database. Traefik and application containers will remain running.'

if update_output=$(CAIRN_IMAGE="$latest_image" "$nerdctl" --address "$socket" compose \
	--project-name cairn -f "$compose_file" up \
	--detach --force-recreate --pull never cairn 2>&1); then
	:
else
	printf '%s\n' "$update_output" >&2
	rollback_update "the Cairn service could not be recreated: $(flatten_error "$update_output")"
fi

if ! wait_for_web 120; then
	rollback_update 'the new Cairn container did not become ready'
fi

persist_image "$latest_image"
write_state updated "$latest_version" 'Cairn updated successfully.'
"$nerdctl" --address "$socket" image rm "$rollback_image" >/dev/null 2>&1 || true
