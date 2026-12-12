#!/bin/sh
set -eu

if [ "$7" = true ]; then
	exec "$1" --address "$2" compose --project-name "$3" \
		-f "$4" -f "$5" up --detach --no-deps --pull always "$6"
fi

exec "$1" --address "$2" compose --project-name "$3" \
	-f "$4" -f "$5" up --detach --pull always "$6"
