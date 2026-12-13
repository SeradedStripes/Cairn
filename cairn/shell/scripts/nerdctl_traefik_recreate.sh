#!/bin/sh
set -eu

if [ -f "$5" ]; then
	set -a
	. "$5"
	set +a
fi

exec "$1" --address "$2" compose --project-name cairn \
	-f "$3" -f "$4" up -d --force-recreate --pull never traefik
