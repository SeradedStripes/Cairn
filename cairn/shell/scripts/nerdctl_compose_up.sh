#!/bin/sh
set -eu

exec "$1" --address "$2" compose --project-name "$3" \
	-f "$4" -f "$5" up --detach --pull always "$6"
