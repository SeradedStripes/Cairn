#!/bin/sh
set -eu

exec "$1" --address "$2" compose --project-name "$3" \
	-f "$4" stop "$5"
