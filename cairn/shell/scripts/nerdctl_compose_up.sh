#!/bin/sh
set -eu

# Serialize container creation with Traefik recreates on the shared lock.
# Concurrent CNI setup can race on the firewall chain creation.

lock_dir="/var/lib/cairn/.traefik-recreate.lock"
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

extra=""
if [ "${7:-}" = "force-recreate" ]; then
	extra="--force-recreate"
fi

set +e
# extra is either empty or the single --force-recreate flag.
"$1" --address "$2" compose --project-name "$3" \
	-f "$4" -f "$5" up --detach --pull always $extra "$6"
status=$?
set -e
release_lock
trap - EXIT
exit $status
