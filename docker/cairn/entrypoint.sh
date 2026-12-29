#!/bin/sh
set -eu

data_dir=${CAIRN_DATA_DIR:-/var/lib/cairn}
mkdir -p "${data_dir}/rqlite"
chmod 700 "${data_dir}/rqlite"

/usr/local/bin/rqlited \
	-node-id cairn \
	-http-addr 127.0.0.1:4001 \
	-raft-addr 127.0.0.1:4002 \
	"${data_dir}/rqlite" &
rqlite_pid=$!
cairn_pid=''

cleanup() {
	trap - EXIT INT TERM
	if [ -n "$cairn_pid" ]; then
		kill -TERM "$cairn_pid" 2>/dev/null || true
		wait "$cairn_pid" 2>/dev/null || true
	fi
	kill -TERM "$rqlite_pid" 2>/dev/null || true
	wait "$rqlite_pid" 2>/dev/null || true
}

trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

attempt=0
until curl -fsS 'http://127.0.0.1:4001/readyz' >/dev/null; do
	if ! kill -0 "$rqlite_pid" 2>/dev/null; then
		echo 'cairn: bundled rqlite exited before becoming ready' >&2
		exit 1
	fi
	attempt=$((attempt + 1))
	if [ "$attempt" -ge 60 ]; then
		echo 'cairn: bundled rqlite did not become ready within 60 seconds' >&2
		exit 1
	fi
	sleep 1
done

/usr/local/bin/cairn &
cairn_pid=$!
status=0
wait "$cairn_pid" || status=$?
exit "$status"
