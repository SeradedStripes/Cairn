#!/bin/sh
set -eu

exec "$1" --address "$2" run --detach --restart=unless-stopped \
	--name "$3" \
	--label "io.cairn.service=$4" \
	--label "io.cairn.deployment=$5" \
	"$6"
