#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "${script_dir}/.." && pwd)
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT INT TERM

mkdir -p "${tmp_dir}/etc/cairn" "${tmp_dir}/data" "${tmp_dir}/bin"
cp "${project_dir}/docker/cairn/update-helper.sh" "${tmp_dir}/update-helper.sh"
chmod 0755 "${tmp_dir}/update-helper.sh"
cat > "${tmp_dir}/etc/cairn/compose.yaml" <<'EOF'
services:
  cairn:
    image: ${CAIRN_IMAGE}
EOF
cat > "${tmp_dir}/etc/cairn/compose.env" <<EOF
CAIRN_IMAGE=ghcr.io/seradedstripes/cairn:v0.0.1
NERDCTL_BIN=${tmp_dir}/bin/nerdctl
TRAEFIK_CONFIG=${tmp_dir}/etc/cairn/traefik.yml
CAIRN_DATA_DIR=${tmp_dir}/data
EOF

cat > "${tmp_dir}/bin/nerdctl" <<'EOF'
#!/bin/sh
set -eu

args=$*
printf '%s | %s\n' "${CAIRN_IMAGE:-}" "$args" >> "$FAKE_NERDCTL_LOG"
case "$args" in
	*'{{.HostConfig.NetworkMode}}'*)
		printf 'host\n'
		;;
	*'logs cairn-traefik-next'*)
		printf 'Starting provider aggregator\n'
		;;
	*'inspect cairn-traefik'*)
		printf '{}\n'
		;;
	*"run --detach"*)
		;;
	*'stop --time 45 cairn-traefik'*)
		;;
	*'rename cairn-traefik-next cairn-traefik'*)
		;;
	*'rm --force cairn-traefik-next'*)
		;;
	*'rm --force cairn-traefik'*)
		;;
	*'rm cairn-traefik'*)
		;;
	*'inspect --format {{.Config.Image}} cairn-traefik'*)
		printf 'cairn-traefik:ci\n'
		;;
	*'inspect --format {{.Config.Image}} cairn'*)
		printf 'cairn:ci\n'
		;;
	*'inspect --format {{.Image}} cairn-traefik'*)
		printf 'sha256:traefik-old\n'
		;;
	*'inspect --format {{.State.Status}} cairn-traefik'*)
		printf 'running\n'
		;;
	*'inspect --format {{.Image}} cairn'*)
		printf 'sha256:old\n'
		;;
	*'inspect --format {{.State.Status}} cairn'*)
		printf 'running\n'
		;;
	*'image inspect --format {{.Id}} cairn-traefik:ci'*)
		printf 'sha256:traefik-old-manifest\n'
		;;
	*'image inspect --format {{.Id}} cairn:ci'*)
		printf 'sha256:old-manifest\n'
		;;
	*'image inspect --format {{.Id}} '*)
		printf 'sha256:new\n'
		;;
	*'image inspect --format {{index .Config.Labels "org.opencontainers.image.version"}} '*)
		printf 'v0.0.2\n'
		;;
	*' pull '*)
		;;
	*' pull cairn'*)
		;;
	*' compose '*up*)
		printf '%s' "$CAIRN_IMAGE" > "$FAKE_CURRENT_IMAGE"
		;;
	*'tag sha256:traefik-old '*)
		;;
	*'tag sha256:old '*)
		;;
	*'image rm '*)
		;;
	*)
		printf 'unexpected fake nerdctl command: %s\n' "$args" >&2
		exit 2
		;;
esac
EOF
cat > "${tmp_dir}/bin/curl" <<'EOF'
#!/bin/sh
set -eu

image=$(cat "$FAKE_CURRENT_IMAGE")
case "$image" in
	cairn-rollback:*) printf '200' ;;
	*)
		if [ "${FAIL_NEW_IMAGE:-0}" = 1 ]; then
			printf '500'
		else
			printf '200'
		fi
		;;
esac
EOF
cat > "${tmp_dir}/bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "${tmp_dir}/bin/nerdctl" "${tmp_dir}/bin/curl" "${tmp_dir}/bin/sleep"

unset CAIRN_UPDATE_NERDCTL_BIN
export PATH="${tmp_dir}/bin:${PATH}"
export FAKE_CURRENT_IMAGE="${tmp_dir}/current-image"
export FAKE_NERDCTL_LOG="${tmp_dir}/nerdctl.log"
export CAIRN_UPDATE_CONTAINERD_SOCKET="${tmp_dir}/containerd.sock"
export CAIRN_UPDATE_COMPOSE_FILE="${tmp_dir}/etc/cairn/compose.yaml"
export CAIRN_UPDATE_COMPOSE_ENV="${tmp_dir}/etc/cairn/compose.env"
export CAIRN_UPDATE_IMAGE=ghcr.io/seradedstripes/cairn:latest
export FAIL_NEW_IMAGE=0

"${tmp_dir}/update-helper.sh" check "${tmp_dir}/data/check.state" v0.0.1 8080 check1
test "$(sed -n '1p' "${tmp_dir}/data/check.state")" = available
test "$(sed -n '3p' "${tmp_dir}/data/check.state")" = v0.0.2

"${tmp_dir}/update-helper.sh" update "${tmp_dir}/data/update.state" v0.0.1 8080 update1
test "$(sed -n '1p' "${tmp_dir}/data/update.state")" = updated
grep -q '^CAIRN_IMAGE=ghcr.io/seradedstripes/cairn:latest$' "${tmp_dir}/etc/cairn/compose.env"
grep -q 'force-recreate.*cairn' "$FAKE_NERDCTL_LOG"
grep -q 'cairn-traefik-next' "$FAKE_NERDCTL_LOG"
grep -q 'rename cairn-traefik-next cairn-traefik' "$FAKE_NERDCTL_LOG"
grep -q '^TRAEFIK_IMAGE=ghcr.io/seradedstripes/cairn-traefik:latest$' "${tmp_dir}/etc/cairn/compose.env"
grep -q 'Traefik was also updated' "${tmp_dir}/data/update.state"
if grep -q 'compose .*no-deps' "$FAKE_NERDCTL_LOG"; then
	echo 'Cairn update helper used an unsupported Compose flag' >&2
	exit 1
fi
if grep -q 'compose .*--env-file' "$FAKE_NERDCTL_LOG"; then
	echo 'Cairn update helper passed Compose interpolation variables into the container' >&2
	exit 1
fi

sed -i 's|^TRAEFIK_IMAGE=.*|TRAEFIK_IMAGE=cairn-traefik:ci|' "${tmp_dir}/etc/cairn/compose.env"
export CAIRN_UPDATE_IMAGE=cairn:ci
export CAIRN_UPDATE_PULL_POLICY=never
"${tmp_dir}/update-helper.sh" check "${tmp_dir}/data/unchanged.state" v0.0.2 8080 check2
test "$(sed -n '1p' "${tmp_dir}/data/unchanged.state")" = up_to_date

export CAIRN_UPDATE_IMAGE=ghcr.io/seradedstripes/cairn:v0.0.3
export FAIL_NEW_IMAGE=1
: > "$FAKE_NERDCTL_LOG"
"${tmp_dir}/update-helper.sh" update "${tmp_dir}/data/rollback.state" v0.0.2 8080 rollback1 \
	>"${tmp_dir}/rollback.stdout" 2>"${tmp_dir}/rollback.stderr" || true
test "$(sed -n '1p' "${tmp_dir}/data/rollback.state")" = failed
grep -q 'previous Cairn image was restored' "${tmp_dir}/data/rollback.state"
grep -q '^CAIRN_IMAGE=cairn-rollback:rollback1$' "${tmp_dir}/etc/cairn/compose.env"
if grep -q 'force-recreate.*traefik' "$FAKE_NERDCTL_LOG"; then
	echo 'Cairn update helper targeted Traefik during a Cairn rollback' >&2
	exit 1
fi

echo 'Cairn update helper tests passed.'
