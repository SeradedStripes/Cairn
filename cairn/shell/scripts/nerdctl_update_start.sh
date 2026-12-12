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
target_image=$9
pull_policy=${10}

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
	--volumes-from cairn \
	--env "CAIRN_UPDATE_IMAGE=${target_image}" \
	--env "CAIRN_UPDATE_PULL_POLICY=${pull_policy}" \
	--entrypoint /usr/local/bin/cairn-update-helper \
	"$image" "$action" "$data_dir/server-update.state" "$current_version" "$web_port" "$job_id"
