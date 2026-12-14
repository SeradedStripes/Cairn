#!/bin/sh
set -eu

exec "$1" --address "$2" inspect --mode=dockercompat \
	--format '{{.State.Pid}}' "$3"
