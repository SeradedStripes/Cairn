#!/bin/sh
set -eu

nerdctl=$1
socket=$2
image=$3
action=$4
current_version=$5
data_dir=$6
web_port=$7
job_id=$8
shift 8
target_image=$1
pull_policy=$2
compose_env=$3
traefik_image=$4

host_path() {
	key=$1
	value=$(sed -n "s/^${key}=//p" "$compose_env" | head -n 1)
	if [ -z "$value" ]; then
		echo "Cairn update helper is missing ${key} in ${compose_env}" >&2
		exit 1
	fi
	printf '%s' "$value"
}

containerd_socket=$(host_path CONTAINERD_SOCKET)
cairn_data_dir=$(host_path CAIRN_DATA_DIR)
compose_file=$(host_path CAIRN_COMPOSE_FILE)
compose_env_source=$(host_path CAIRN_COMPOSE_ENV)
nerdctl_data_dir=$(host_path NERDCTL_DATA_DIR)
containerd_root_dir=$(host_path CONTAINERD_ROOT_DIR)
cni_bin_dir=$(host_path CNI_BIN_DIR)
cni_conf_dir=$(host_path CNI_CONF_DIR)
cni_data_dir=$(host_path CNI_DATA_DIR)
nerdctl_bin=$(host_path NERDCTL_BIN)

running=$("$nerdctl" --address "$socket" inspect \
	--format '{{.State.Running}}' cairn-update-runner 2>/dev/null || true)
if [ "$running" = true ]; then
	echo 'a Cairn update job is already running' >&2
	exit 1
fi
if [ "$running" = false ]; then
	"$nerdctl" --address "$socket" rm --force cairn-update-runner >/dev/null
fi

exec "$nerdctl" --address "$socket" run --detach \
	--name cairn-update-runner \
	--pull never \
	--net host \
	--pid host \
	--privileged \
	--volume "${containerd_socket}:/run/containerd/containerd.sock" \
	--volume "${cairn_data_dir}:/var/lib/cairn" \
	--volume "${compose_file}:/etc/cairn/compose.yaml:ro" \
	--volume "${compose_env_source}:/etc/cairn/compose.env" \
	--volume "${nerdctl_data_dir}:/var/lib/nerdctl" \
	--volume "${containerd_root_dir}:/var/lib/containerd:ro" \
	--volume "${nerdctl_bin}:${nerdctl_bin}:ro" \
	--volume "${cni_bin_dir}:/opt/cni/bin:ro" \
	--volume "${cni_conf_dir}:/etc/cni/net.d" \
	--volume "${cni_data_dir}:/var/lib/cni" \
	--env "CAIRN_UPDATE_IMAGE=${target_image}" \
	--env "CAIRN_TRAEFIK_IMAGE=${traefik_image}" \
	--env "CAIRN_UPDATE_PULL_POLICY=${pull_policy}" \
	--entrypoint /bin/sh \
	"$image" /usr/local/bin/cairn-update-helper "$action" "$data_dir/server-update.state" \
	"$current_version" "$web_port" "$job_id"
