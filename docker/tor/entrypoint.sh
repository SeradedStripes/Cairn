#!/bin/sh
set -eu

if ! id tor >/dev/null 2>&1; then
	adduser -S -D -H -h /var/lib/cairn-tor tor
fi

mkdir -p /var/lib/cairn-tor/data
chown -R tor:tor /var/lib/cairn-tor

for dir in /var/lib/cairn-tor/data/*; do
	if [ -d "$dir" ]; then
		chmod 700 "$dir"
	fi
done

exec su-exec tor tor -f /var/lib/cairn-tor/torrc
