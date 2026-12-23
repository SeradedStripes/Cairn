#!/bin/sh
set -eu

exec "$1" --address "$2" ps --all \
	--filter "label=com.docker.compose.project=$3" \
	--filter "label=com.docker.compose.service=$4" \
	--format '{{.ID}}|{{.Status}}'
