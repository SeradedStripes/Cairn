#!/bin/sh
set -eu

# CI smoke test entrypoint.
# Sources the shared helpers and then each stage in order.

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

. "${script_dir}/ci-smoke/lib.sh"
. "${script_dir}/ci-smoke/setup.sh"
. "${script_dir}/ci-smoke/deploy.sh"
. "${script_dir}/ci-smoke/metrics.sh"
. "${script_dir}/ci-smoke/update.sh"
. "${script_dir}/ci-smoke/tor.sh"
