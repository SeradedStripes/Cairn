#!/bin/sh
set -eu

nerdctl=$1
socket=$2
shift 2
exec "$nerdctl" --address "$socket" rm --force "$@"
