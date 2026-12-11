#!/bin/sh
set -eu

exec "$1" --address "$2" ps --all --quiet --filter "label=io.cairn.service=$3"
