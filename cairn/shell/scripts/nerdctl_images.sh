#!/bin/sh
set -eu

exec "$1" --address "$2" images \
	--format '{{.ID}}|{{.Repository}}|{{.Tag}}|{{.Size}}'
