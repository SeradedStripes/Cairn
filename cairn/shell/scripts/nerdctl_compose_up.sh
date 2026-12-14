#!/bin/sh
set -eu

# Serialize container creation with Traefik recreates on the shared lock.
# Concurrent CNI setup can race on the firewall chain creation.

lock_dir="${CAIRN_DATA_DIR:-/var/lib/cairn}/.traefik-recreate.lock"
mkdir -p "$(dirname "$lock_dir")" 2>/dev/null || true
if [ ! -d "$(dirname "$lock_dir")" ]; then
	lock_dir="${TMPDIR:-/tmp}/cairn-traefik-recreate.lock"
fi

release_lock() {
	rmdir "$lock_dir" 2>/dev/null || true
}

attempt=0
while ! mkdir "$lock_dir" 2>/dev/null; do
	attempt=$((attempt + 1))
	if [ "$attempt" -ge 600 ]; then
		rm -rf "$lock_dir"
		mkdir "$lock_dir" 2>/dev/null || exit 1
		break
	fi
	sleep 1
done
trap release_lock EXIT

set +e
"$1" --address "$2" compose --project-name "$3" \
	-f "$4" -f "$5" up --detach --pull always "$6"
status=$?
set -e
release_lock
trap - EXIT
exit $status
