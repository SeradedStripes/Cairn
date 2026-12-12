#!/bin/sh
set -eu

action=$1
state_file=$2
current_version=$3
web_port=$4
job_id=$5
nerdctl=${CAIRN_UPDATE_NERDCTL_BIN:-/usr/local/bin/nerdctl}
socket=${CAIRN_UPDATE_CONTAINERD_SOCKET:-/run/containerd/containerd.sock}
compose_file=${CAIRN_UPDATE_COMPOSE_FILE:-/etc/cairn/compose.yaml}
compose_env=${CAIRN_UPDATE_COMPOSE_ENV:-/etc/cairn/compose.env}
latest_image=${CAIRN_UPDATE_IMAGE:-ghcr.io/seradedstripes/cairn:latest}
pull_policy=${CAIRN_UPDATE_PULL_POLICY:-always}
working_env=''
rollback_env=''

cleanup() {
	[ -z "$working_env" ] || rm -f "$working_env"
	[ -z "$rollback_env" ] || rm -f "$rollback_env"
}
trap cleanup EXIT

write_state() {
	status=$1
	available_version=$2
	message=$3
	tmp_file="${state_file}.new-${job_id}"
	printf '%s\n%s\n%s\n%s\n' "$status" "$current_version" "$available_version" "$message" > "$tmp_file"
	chmod 0600 "$tmp_file"
	mv "$tmp_file" "$state_file"
}

compose_env_for_image() {
	image=$1
	output=$2
	awk -v image="$image" '
		/^CAIRN_IMAGE=/ { print "CAIRN_IMAGE=" image; updated = 1; next }
		{ print }
		END { if (!updated) print "CAIRN_IMAGE=" image }
	' "$compose_env" > "$output"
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
	rollback_env="${state_file}.rollback-env-${job_id}"
	compose_env_for_image "$rollback_image" "$rollback_env"
	if ! "$nerdctl" --address "$socket" compose \
		--project-name cairn --env-file "$rollback_env" -f "$compose_file" up \
		--detach --no-deps --force-recreate --pull never cairn; then
		write_state failed "$latest_version" 'Update failed, and automatic rollback could not start.'
		exit 1
	fi
	if wait_for_web 60; then
		cat "$rollback_env" > "$compose_env"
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

write_state checking '' 'Checking the latest published Cairn image.'
current_image_id=$("$nerdctl" --address "$socket" inspect --format '{{.Image}}' cairn) || {
	write_state failed '' 'Could not inspect the running Cairn image.'
	exit 1
}
working_env="${state_file}.compose-env-${job_id}"
compose_env_for_image "$latest_image" "$working_env"
case "$pull_policy" in
	always)
		"$nerdctl" --address "$socket" compose \
			--project-name cairn --env-file "$working_env" -f "$compose_file" pull cairn || {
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

if ! "$nerdctl" --address "$socket" compose \
	--project-name cairn --env-file "$working_env" -f "$compose_file" up \
	--detach --no-deps --force-recreate --pull never cairn; then
	rollback_update 'the Cairn service could not be recreated'
fi

if ! wait_for_web 120; then
	rollback_update 'the new Cairn container did not become ready'
fi

cat "$working_env" > "$compose_env"
write_state updated "$latest_version" 'Cairn updated successfully.'
"$nerdctl" --address "$socket" image rm "$rollback_image" >/dev/null 2>&1 || true
