#!/bin/sh
set -eu

if [ "$7" = true ]; then
	exec "$1" --address "$2" compose --project-name "$3" \
		-f "$4" -f "$5" up --detach --no-deps --wait --wait-timeout 120 \
		--pull always "$6"
fi

exec "$1" --address "$2" compose --project-name "$3" \
	-f "$4" -f "$5" up --detach --wait --wait-timeout 120 \
	--pull always "$6"
