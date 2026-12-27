#!/bin/sh
set -eu

exec "$1" --address "$2" ps -a --format '{{.ID}}|{{.Names}}|{{.Image}}|{{.Status}}'
