#!/bin/sh
set -eu

exec "$1" --address "$2" logs --tail 15 "$3" 2>&1
