#!/bin/sh
set -eu

bin=$1
socket=$2
shift 2
exec "$bin" --address "$socket" inspect --mode=dockercompat \
	--format '{{.Name}}|{{.State.Pid}}' "$@"
