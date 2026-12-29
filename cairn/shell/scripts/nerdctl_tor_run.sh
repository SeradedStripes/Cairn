#!/bin/sh
set -eu

exec "$1" --address "$2" run -d --name cairn-tor --restart unless-stopped -v "$4:/var/lib/cairn-tor" --network "$5" "$3"
