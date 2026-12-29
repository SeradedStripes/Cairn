#!/bin/sh
set -eu

exec "$1" --address "$2" image inspect "$3" >/dev/null 2>&1
