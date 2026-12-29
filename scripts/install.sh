#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
	echo 'cairn installer: run this script as root' >&2
	exit 1
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd || echo '')
project_dir=''
if [ -n "${script_dir}" ] && [ -f "${script_dir}/../deploy/compose.yaml" ]; then
	project_dir=$(CDPATH= cd -- "${script_dir}/.." && pwd)
elif [ -f ./deploy/compose.yaml ]; then
	project_dir=$(pwd)
fi

download_file() {
	url=$1
	output=$2
	if curl -fsSL "${url}" -o "${output}" && [ -s "${output}" ]; then
		return 0
	fi
	rm -f "${output}"
	return 1
}

cairn_repo=${CAIRN_REPO:-https://github.com/SeradedStripes/Cairn}
cairn_ref=${CAIRN_REF:-}
temp_dir=''
compose_source=''
traefik_source=''
if [ -n "${project_dir}" ]; then
	compose_source="${project_dir}/deploy/compose.yaml"
	traefik_source="${project_dir}/docker/traefik/traefik.yml"
else
	temp_dir=$(mktemp -d)
	trap 'rm -rf "${temp_dir}"' EXIT
	if [ -z "${cairn_ref}" ]; then
		release_url="$(curl -fsSL -o /dev/null -w '%{url_effective}' "${cairn_repo}/releases/latest" 2>/dev/null || true)"
		cairn_ref=${release_url##*/releases/tag/}
		case "${cairn_ref}" in
			v[0-9]*) ;;
			*)
				echo 'cairn installer: could not resolve the latest Cairn release' >&2
				exit 1
				;;
		esac
	fi
	if ! download_file "${cairn_repo}/releases/download/${cairn_ref}/compose.yaml" "${temp_dir}/compose.yaml" \
		&& ! download_file "${cairn_repo}/raw/${cairn_ref}/deploy/compose.yaml" "${temp_dir}/compose.yaml"; then
		echo 'cairn installer: could not download deploy/compose.yaml' >&2
		exit 1
	fi
	if ! download_file "${cairn_repo}/releases/download/${cairn_ref}/traefik.yml" "${temp_dir}/traefik.yml" \
		&& ! download_file "${cairn_repo}/raw/${cairn_ref}/docker/traefik/traefik.yml" "${temp_dir}/traefik.yml"; then
		echo 'cairn installer: could not download docker/traefik/traefik.yml' >&2
		exit 1
	fi
	compose_source="${temp_dir}/compose.yaml"
	traefik_source="${temp_dir}/traefik.yml"
	export CAIRN_REF="${cairn_ref}"
fi

command -v nerdctl >/dev/null 2>&1 || {
	echo 'cairn installer: nerdctl is required' >&2
	exit 1
}
containerd_socket=${CAIRN_HOST_CONTAINERD_SOCKET:-/run/containerd/containerd.sock}
nerdctl_bin=$(readlink -f "$(command -v nerdctl)")
cni_bin_dir=${CNI_BIN_DIR:-}
if [ -z "$cni_bin_dir" ]; then
	if [ -x /opt/cni/bin/bridge ]; then
		cni_bin_dir=/opt/cni/bin
	elif [ -x /usr/libexec/cni/bridge ]; then
		cni_bin_dir=/usr/libexec/cni
	else
		cni_bin_dir=/opt/cni/bin
	fi
fi
cni_conf_dir=${CNI_CONF_DIR:-/etc/cni/net.d}
cni_data_dir=${CNI_DATA_DIR:-/var/lib/cni}
cairn_data_dir=${CAIRN_HOST_DATA_DIR:-/var/lib/cairn}
nerdctl_data_dir=${NERDCTL_DATA_DIR:-/var/lib/nerdctl}
containerd_root_dir=${CONTAINERD_ROOT_DIR:-/var/lib/containerd}
cairn_config=${CAIRN_HOST_CONFIG:-/etc/cairn/config.json}
cairn_compose_file=${CAIRN_COMPOSE_FILE:-/etc/cairn/compose.yaml}
cairn_compose_env=${CAIRN_COMPOSE_ENV:-/etc/cairn/compose.env}
traefik_config=${TRAEFIK_CONFIG:-/etc/cairn/traefik.yml}
cairn_version=${CAIRN_VERSION:-${cairn_ref:-latest}}
cairn_web_port=${CAIRN_WEB_PORT:-8080}
cairn_pull_policy=${CAIRN_PULL_POLICY:-always}
cairn_update_image=${CAIRN_UPDATE_IMAGE:-ghcr.io/seradedstripes/cairn:latest}
cairn_update_pull_policy=${CAIRN_UPDATE_PULL_POLICY:-always}
cairn_traefik_http_port=${TRAEFIK_HTTP_PORT:-80}
cairn_traefik_https_port=${TRAEFIK_HTTPS_PORT:-443}
cairn_image=${CAIRN_IMAGE:-ghcr.io/seradedstripes/cairn:${cairn_version}}
traefik_image=${TRAEFIK_IMAGE:-ghcr.io/seradedstripes/cairn-traefik:latest}
tor_image=${CAIRN_TOR_IMAGE:-ghcr.io/seradedstripes/cairn-tor:latest}
case "$cairn_pull_policy" in
	always | missing | never) ;;
	*)
		echo 'cairn installer: CAIRN_PULL_POLICY must be always, missing, or never' >&2
		exit 1
		;;
esac
case "$cairn_update_pull_policy" in
	always | never) ;;
	*)
		echo 'cairn installer: CAIRN_UPDATE_PULL_POLICY must be always or never' >&2
		exit 1
		;;
esac

if [ ! -S "$containerd_socket" ]; then
	echo "cairn installer: containerd socket not found: ${containerd_socket}" >&2
	exit 1
fi
mkdir -p "$cni_conf_dir"
if [ ! -d "$cni_bin_dir" ] || [ ! -d "$cni_conf_dir" ]; then
	echo 'cairn installer: nerdctl CNI plugin and config directories are required' >&2
	echo 'Set CNI_BIN_DIR and CNI_CONF_DIR to their host paths.' >&2
	exit 1
fi
if [ ! -d "$containerd_root_dir" ]; then
	echo "cairn installer: containerd root directory not found: ${containerd_root_dir}" >&2
	echo 'Set CONTAINERD_ROOT_DIR to the host containerd root.' >&2
	exit 1
fi
nerdctl --address "$containerd_socket" info >/dev/null
nerdctl --address "$containerd_socket" compose version >/dev/null

mkdir -p "$(dirname -- "$cairn_config")" "$(dirname -- "$cairn_compose_file")" \
	"$(dirname -- "$cairn_compose_env")" "$(dirname -- "$traefik_config")"
mkdir -p "$nerdctl_data_dir" "$cni_data_dir" "${cairn_data_dir}/traefik/dynamic"
chmod 0755 "${cairn_data_dir}/traefik" "${cairn_data_dir}/traefik/dynamic"

cp "${compose_source}" "$cairn_compose_file"
cat > "$cairn_compose_env" <<EOF
CONTAINERD_SOCKET=${containerd_socket}
CAIRN_DATA_DIR=${cairn_data_dir}
CAIRN_CONFIG=${cairn_config}
CAIRN_COMPOSE_FILE=${cairn_compose_file}
CAIRN_COMPOSE_ENV=${cairn_compose_env}
TRAEFIK_CONFIG=${traefik_config}
NERDCTL_DATA_DIR=${nerdctl_data_dir}
CONTAINERD_ROOT_DIR=${containerd_root_dir}
NERDCTL_BIN=${nerdctl_bin}
CNI_BIN_DIR=${cni_bin_dir}
CNI_CONF_DIR=${cni_conf_dir}
CNI_DATA_DIR=${cni_data_dir}
CAIRN_WEB_PORT=${cairn_web_port}
CAIRN_PULL_POLICY=${cairn_pull_policy}
CAIRN_UPDATE_IMAGE=${cairn_update_image}
CAIRN_UPDATE_PULL_POLICY=${cairn_update_pull_policy}
TRAEFIK_HTTP_PORT=${cairn_traefik_http_port}
TRAEFIK_HTTPS_PORT=${cairn_traefik_https_port}
CAIRN_IMAGE=${cairn_image}
TRAEFIK_IMAGE=${traefik_image}
CAIRN_TOR_IMAGE=${tor_image}
EOF
chmod 0600 "$cairn_compose_env"

if [ ! -f "$cairn_config" ]; then
	cat > "$cairn_config" <<EOF
{
  "containerd_socket": "/run/containerd/containerd.sock",
  "nerdctl_bin": "${nerdctl_bin}",
  "data_dir": "/var/lib/cairn",
  "rqlite_addr": "http://127.0.0.1:4001",
  "web_addr": ":8080",
  "auth_session_ttl_hours": 168,
  "updater_poll_seconds": 5,
  "self_update_poll_seconds": 21600,
  "proxy_dynamic_dir": "/var/lib/cairn/traefik/dynamic",
  "proxy_network": "cairn-traefik",
  "traefik_config": "/etc/cairn/traefik.yml",
  "traefik_compose_file": "/etc/cairn/compose.yaml",
  "traefik_compose_env": "/etc/cairn/compose.env",
  "traefik_ports_override": "/var/lib/cairn/traefik-ports.yaml",
  "flags": {
    "auth": true,
    "proxy": true,
    "tor": true,
    "self_update": false
  }
}
EOF
	chmod 0600 "$cairn_config"
fi

if [ ! -f "$traefik_config" ]; then
	cp "${traefik_source}" "$traefik_config"
	chmod 0644 "$traefik_config"
	if [ "$cairn_traefik_http_port" != 80 ]; then
		sed -i "s/address: \":80\"/address: \":${cairn_traefik_http_port}\"/" "$traefik_config"
	fi
	if [ "$cairn_traefik_https_port" != 443 ]; then
		sed -i "s/address: \":443\"/address: \":${cairn_traefik_https_port}\"/" "$traefik_config"
	fi
fi

nerdctl --address "$containerd_socket" network inspect cairn-traefik >/dev/null 2>&1 \
	|| nerdctl --address "$containerd_socket" network create cairn-traefik

export CONTAINERD_SOCKET="$containerd_socket"
export NERDCTL_BIN="$nerdctl_bin"
export CNI_BIN_DIR="$cni_bin_dir"
export CNI_CONF_DIR="$cni_conf_dir"
export CNI_DATA_DIR="$cni_data_dir"
export CAIRN_DATA_DIR="$cairn_data_dir"
export NERDCTL_DATA_DIR="$nerdctl_data_dir"
export CONTAINERD_ROOT_DIR="$containerd_root_dir"
export CAIRN_CONFIG="$cairn_config"
export CAIRN_COMPOSE_FILE="$cairn_compose_file"
export CAIRN_COMPOSE_ENV="$cairn_compose_env"
export TRAEFIK_CONFIG="$traefik_config"
export CAIRN_WEB_PORT="$cairn_web_port"
export CAIRN_PULL_POLICY="$cairn_pull_policy"
export CAIRN_UPDATE_IMAGE="$cairn_update_image"
export CAIRN_UPDATE_PULL_POLICY="$cairn_update_pull_policy"
export TRAEFIK_HTTP_PORT="$cairn_traefik_http_port"
export TRAEFIK_HTTPS_PORT="$cairn_traefik_https_port"
export CAIRN_IMAGE="$cairn_image"
export TRAEFIK_IMAGE="$traefik_image"
export CAIRN_TOR_IMAGE="$tor_image"

if [ "$cairn_pull_policy" = always ]; then
	nerdctl --address "$containerd_socket" compose --project-name cairn \
		-f "$cairn_compose_file" pull
fi
# Pull the Tor image at install time so enabling Tor never needs a fresh pull.
# A failed pull only warns, since Tor is optional and pulls again on first use.
if [ "$cairn_pull_policy" = always ]; then
	nerdctl --address "$containerd_socket" pull "$tor_image" \
		|| echo 'cairn installer: warning: could not pull the Tor image' >&2
elif [ "$cairn_pull_policy" = missing ]; then
	if ! nerdctl --address "$containerd_socket" image inspect "$tor_image" >/dev/null 2>&1; then
		nerdctl --address "$containerd_socket" pull "$tor_image" \
			|| echo 'cairn installer: warning: could not pull the Tor image' >&2
	fi
fi
compose_up_pull_policy=$cairn_pull_policy
if [ "$cairn_pull_policy" = always ]; then
	compose_up_pull_policy=never
fi

ensure_service() {
	service=$1
	container=$2
	image=$3
	current_image_id=$(nerdctl --address "$containerd_socket" inspect \
		--format '{{.Image}}' "$container" 2>/dev/null || true)
	target_image_id=$(nerdctl --address "$containerd_socket" image inspect \
		--format '{{.Id}}' "$image" 2>/dev/null || true)
	if [ -z "$current_image_id" ] || [ "$current_image_id" != "$target_image_id" ]; then
		nerdctl --address "$containerd_socket" compose --project-name cairn \
			-f "$cairn_compose_file" up -d --force-recreate --pull "$compose_up_pull_policy" "$service"
	else
		nerdctl --address "$containerd_socket" compose --project-name cairn \
			-f "$cairn_compose_file" up -d --pull "$compose_up_pull_policy" "$service"
	fi
}

ensure_service cairn cairn "$cairn_image"
ensure_service traefik cairn-traefik "$traefik_image"
