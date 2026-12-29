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
traefik_target_image=${CAIRN_TRAEFIK_IMAGE:-ghcr.io/seradedstripes/cairn-traefik:latest}
pull_policy=${CAIRN_UPDATE_PULL_POLICY:-always}

load_compose_env() {
	while IFS='=' read -r key value || [ -n "$key" ]; do
		case "$key" in
			CONTAINERD_SOCKET | CAIRN_DATA_DIR | CAIRN_CONFIG | CAIRN_COMPOSE_FILE | CAIRN_COMPOSE_ENV | TRAEFIK_CONFIG | NERDCTL_DATA_DIR | CONTAINERD_ROOT_DIR | NERDCTL_BIN | CNI_BIN_DIR | CNI_CONF_DIR | CNI_DATA_DIR | CAIRN_WEB_PORT | CAIRN_PULL_POLICY | CAIRN_UPDATE_IMAGE | CAIRN_UPDATE_PULL_POLICY | CAIRN_TOR_IMAGE | TRAEFIK_HTTP_PORT | TRAEFIK_HTTPS_PORT | CAIRN_IMAGE | TRAEFIK_IMAGE)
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
	printf '%s' "$1" | tr '\n' ' ' | tail -c 240
}

persist_setting() {
	key=$1
	value=$2
	tmp_file="${state_file}.compose-env-${job_id}"
	awk -v key="$key" -v value="$value" '
		index($0, key "=") == 1 { print key "=" value; updated = 1; next }
		{ print }
		END { if (!updated) print key "=" value }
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
		persist_setting CAIRN_IMAGE "$rollback_image"
		write_state failed "$latest_version" 'Update failed. The previous Cairn image was restored.'
	else
		write_state failed "$latest_version" 'Update and rollback failed. Check nerdctl logs.'
	fi
	exit 1
}

wait_for_traefik() {
	wait_attempts=$1
	wait_attempt=0
	while [ "$wait_attempt" -lt "$wait_attempts" ]; do
		container_status=$("$nerdctl" --address "$socket" inspect \
			--format '{{.State.Status}}' cairn-traefik 2>/dev/null || true)
		if [ "$container_status" = running ]; then
			return 0
		fi
		wait_attempt=$((wait_attempt + 1))
		sleep 1
	done
	return 1
}

rollback_traefik_update() {
	reason=$1
	echo "cairn update failed: ${reason}. Restoring the previous Traefik image." >&2
	# A renamed blue/green container can look like an orphan to Compose and block creation by name, so clear both slots first.
	"$nerdctl" --address "$socket" rm --force cairn-traefik >/dev/null 2>&1 || true
	"$nerdctl" --address "$socket" rm --force cairn-traefik-next >/dev/null 2>&1 || true
	if rollback_output=$(TRAEFIK_IMAGE="$traefik_rollback_image" "$nerdctl" --address "$socket" compose \
		--project-name cairn -f "$compose_file" up \
		--detach --force-recreate --pull never traefik 2>&1); then
		:
	else
		printf '%s\n' "$rollback_output" >&2
		message=$(flatten_error "$rollback_output")
		write_state failed "$latest_version" "Cairn updated, but the Traefik rollback could not start: ${message}"
		exit 1
	fi
	if wait_for_traefik 60; then
		persist_setting TRAEFIK_IMAGE "$previous_traefik_image"
		write_state failed "$latest_version" 'Cairn updated, but the Traefik update failed. The previous Traefik image was restored.'
	else
		write_state failed "$latest_version" 'Cairn updated, but Traefik update and rollback failed. Check nerdctl logs.'
	fi
	exit 1
}

bluegreen_traefik() {
	bluegreen_lock_dir="/var/lib/cairn/.traefik-recreate.lock"
	mkdir -p "$(dirname "$bluegreen_lock_dir")" 2>/dev/null || true
	if [ ! -d "$(dirname "$bluegreen_lock_dir")" ]; then
		bluegreen_lock_dir="${TMPDIR:-/tmp}/cairn-traefik-recreate.lock"
	fi
	bluegreen_attempt=0
	bluegreen_acquired=false
	while ! mkdir "$bluegreen_lock_dir" 2>/dev/null; do
		bluegreen_attempt=$((bluegreen_attempt + 1))
		if [ "$bluegreen_attempt" -ge 180 ]; then
			rm -rf "$bluegreen_lock_dir"
			if mkdir "$bluegreen_lock_dir" 2>/dev/null; then
				bluegreen_acquired=true
			fi
			break
		fi
		sleep 1
	done
	if [ "$bluegreen_attempt" -lt 180 ]; then
		bluegreen_acquired=true
	fi
	if [ "$bluegreen_acquired" != true ]; then
		return 1
	fi
	bluegreen_traefik_inner "$1"
	bluegreen_result=$?
	rmdir "$bluegreen_lock_dir" 2>/dev/null || true
	return $bluegreen_result
}

bluegreen_traefik_inner() {
	bluegreen_image=$1
	if ! "$nerdctl" --address "$socket" inspect cairn-traefik >/dev/null 2>&1; then
		if "$nerdctl" --address "$socket" inspect cairn-traefik-next >/dev/null 2>&1; then
			"$nerdctl" --address "$socket" rename cairn-traefik-next cairn-traefik
			return $?
		fi
		TRAEFIK_IMAGE="$bluegreen_image" "$nerdctl" --address "$socket" compose \
			--project-name cairn -f "$compose_file" up \
			--detach --force-recreate --pull never traefik
		return $?
	fi
	network_mode=$("$nerdctl" --address "$socket" inspect \
		--format '{{.HostConfig.NetworkMode}}' cairn-traefik 2>/dev/null || true)
	if [ "$network_mode" != host ]; then
		TRAEFIK_IMAGE="$bluegreen_image" "$nerdctl" --address "$socket" compose \
			--project-name cairn -f "$compose_file" up \
			--detach --force-recreate --pull never traefik
		return $?
	fi
	"$nerdctl" --address "$socket" rm --force cairn-traefik-next >/dev/null 2>&1 || true
	if ! "$nerdctl" --address "$socket" run --detach \
		--name cairn-traefik-next \
		--pull never \
		--net host \
		--restart unless-stopped \
		--volume "${TRAEFIK_CONFIG:-/etc/cairn/traefik.yml}:/etc/traefik/traefik.yml:ro" \
		--volume "${CAIRN_DATA_DIR:-/var/lib/cairn}/traefik/dynamic:/var/lib/cairn/traefik/dynamic:ro" \
		--volume "${CAIRN_DATA_DIR:-/var/lib/cairn}/traefik:/etc/traefik/state" \
		--label com.docker.compose.project=cairn \
		--label com.docker.compose.service=traefik \
		--label com.docker.compose.container-number=1 \
		"$bluegreen_image"; then
		return 1
	fi
	bluegreen_attempt=0
	bluegreen_ready=false
	while [ "$bluegreen_attempt" -lt 60 ]; do
		if "$nerdctl" --address "$socket" logs cairn-traefik-next 2>/dev/null \
			| grep -q 'Starting provider aggregator'; then
			bluegreen_ready=true
			break
		fi
		bluegreen_attempt=$((bluegreen_attempt + 1))
		sleep 1
	done
	if [ "$bluegreen_ready" != true ]; then
		"$nerdctl" --address "$socket" rm --force cairn-traefik-next >/dev/null 2>&1 || true
		return 1
	fi
	if ! "$nerdctl" --address "$socket" stop --time 45 cairn-traefik; then
		"$nerdctl" --address "$socket" rm --force cairn-traefik-next >/dev/null 2>&1 || true
		return 1
	fi
	"$nerdctl" --address "$socket" rm cairn-traefik || return 1
	"$nerdctl" --address "$socket" rename cairn-traefik-next cairn-traefik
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
current_image_ref=$("$nerdctl" --address "$socket" inspect --format '{{.Config.Image}}' cairn 2>/dev/null || true)
current_image_manifest_id=''
if [ -n "$current_image_ref" ]; then
	current_image_manifest_id=$("$nerdctl" --address "$socket" image inspect \
		--format '{{.Id}}' "$current_image_ref" 2>/dev/null || true)
fi
current_traefik_image_id=$("$nerdctl" --address "$socket" inspect \
	--format '{{.Image}}' cairn-traefik 2>/dev/null || true)
current_traefik_image_ref=$("$nerdctl" --address "$socket" inspect \
	--format '{{.Config.Image}}' cairn-traefik 2>/dev/null || true)
current_traefik_manifest_id=''
if [ -n "$current_traefik_image_ref" ]; then
	current_traefik_manifest_id=$("$nerdctl" --address "$socket" image inspect \
		--format '{{.Id}}' "$current_traefik_image_ref" 2>/dev/null || true)
fi
previous_traefik_image=${TRAEFIK_IMAGE:-$traefik_target_image}
if [ "$pull_policy" = never ] && [ -n "${TRAEFIK_IMAGE:-}" ]; then
	traefik_target_image=$TRAEFIK_IMAGE
fi
case "$pull_policy" in
	always)
		CAIRN_IMAGE="$latest_image" "$nerdctl" --address "$socket" compose \
			--project-name cairn -f "$compose_file" pull cairn || {
			write_state failed '' 'Could not pull the latest Cairn image.'
			exit 1
		}
		"$nerdctl" --address "$socket" pull "$traefik_target_image" || {
			write_state failed '' 'Could not pull the latest Traefik image.'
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
latest_traefik_image_id=$("$nerdctl" --address "$socket" image inspect \
	--format '{{.Id}}' "$traefik_target_image" 2>/dev/null || true)
cairn_changed=false
if [ -n "$current_image_manifest_id" ] && [ -n "$latest_image_id" ]; then
	if [ "$current_image_manifest_id" != "$latest_image_id" ]; then
		cairn_changed=true
	fi
elif [ "$current_image_id" != "$latest_image_id" ]; then
	cairn_changed=true
fi
traefik_changed=false
traefik_version=latest
if [ -n "$current_traefik_manifest_id" ] && [ -n "$latest_traefik_image_id" ]; then
	if [ "$current_traefik_manifest_id" != "$latest_traefik_image_id" ]; then
		traefik_changed=true
		traefik_version=$(image_version "$traefik_target_image")
	fi
fi

if [ "$cairn_changed" = false ] && [ "$traefik_changed" = false ]; then
	write_state up_to_date "$latest_version" 'Cairn is already using the latest image.'
	exit 0
fi

if [ "$action" = check ]; then
	if [ "$cairn_changed" = true ]; then
		write_state available "$latest_version" 'A newer Cairn image is available.'
	else
		write_state available "$traefik_version" 'A newer Traefik image is available.'
	fi
	exit 0
fi

rollback_image="cairn-rollback:${job_id}"
"$nerdctl" --address "$socket" tag "$current_image_id" "$rollback_image" || {
	write_state failed "$latest_version" 'Could not preserve the previous Cairn image for rollback.'
	exit 1
}
traefik_rollback_image=''
if [ "$traefik_changed" = true ]; then
	traefik_rollback_image="cairn-traefik-rollback:${job_id}"
	"$nerdctl" --address "$socket" tag "$current_traefik_image_id" "$traefik_rollback_image" || {
		write_state failed "$latest_version" 'Could not preserve the previous Traefik image for rollback.'
		exit 1
	}
	write_state updating "$latest_version" 'Updating Cairn and Traefik. Application containers will remain running.'
else
	write_state updating "$latest_version" 'Updating Cairn and its bundled database. Traefik and application containers will remain running.'
fi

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

persist_setting CAIRN_IMAGE "$latest_image"

if [ "$traefik_changed" = true ]; then
	echo 'cairn update: recreating Traefik (blue/green)' >&2
	if traefik_output=$(bluegreen_traefik "$traefik_target_image" 2>&1); then
		:
	else
		printf '%s\n' "$traefik_output" >&2
		rollback_traefik_update "the Traefik service could not be recreated: $(flatten_error "$traefik_output")"
	fi
	if ! wait_for_traefik 60; then
		rollback_traefik_update 'the new Traefik container did not become ready'
	fi
	persist_setting TRAEFIK_IMAGE "$traefik_target_image"
	write_state updated "$latest_version" 'Cairn updated successfully. Traefik was also updated.'
	"$nerdctl" --address "$socket" image rm "$traefik_rollback_image" >/dev/null 2>&1 || true
else
	write_state updated "$latest_version" 'Cairn updated successfully.'
fi
"$nerdctl" --address "$socket" image rm "$rollback_image" >/dev/null 2>&1 || true
