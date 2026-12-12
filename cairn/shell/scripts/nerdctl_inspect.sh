#!/bin/sh
set -eu

exec "$1" --address "$2" inspect "$3"
