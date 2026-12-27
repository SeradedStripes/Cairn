#!/bin/sh
set -eu

exec "$1" --address "$2" login "$3" --username "$4" --password-stdin < "$5"
