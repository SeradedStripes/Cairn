#!/bin/sh
set -eu

exec "$1" --address "$2" network inspect "$3"
