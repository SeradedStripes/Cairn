#!/bin/sh
set -eu

exec "$1" --address "$2" ps --format '{{.ID}}|{{.Names}}|{{.Image}}|{{.Status}}'
