#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
	echo 'cairn installer: run this script as root' >&2
	exit 1
fi

command -v nerdctl >/dev/null 2>&1 || {
	echo 'cairn installer: nerdctl is required' >&2
	exit 1
}

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "${script_dir}/.." && pwd)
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
traefik_config=${TRAEFIK_CONFIG:-/etc/cairn/traefik.yml}
cairn_version=${CAIRN_VERSION:-latest}
cairn_web_port=${CAIRN_WEB_PORT:-8080}
cairn_pull_policy=${CAIRN_PULL_POLICY:-always}
cairn_traefik_http_port=${TRAEFIK_HTTP_PORT:-80}
cairn_traefik_https_port=${TRAEFIK_HTTPS_PORT:-443}
cairn_image=${CAIRN_IMAGE:-ghcr.io/seradedstripes/cairn:${cairn_version}}
traefik_image=${TRAEFIK_IMAGE:-ghcr.io/seradedstripes/cairn-traefik:${cairn_version}}
case "$cairn_pull_policy" in
	always | missing | never) ;;
	*)
		echo 'cairn installer: CAIRN_PULL_POLICY must be always, missing, or never' >&2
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

mkdir -p "$(dirname -- "$cairn_config")" "$(dirname -- "$traefik_config")"
mkdir -p "$nerdctl_data_dir" "$cni_data_dir" "${cairn_data_dir}/traefik/dynamic"
chmod 0755 "${cairn_data_dir}/traefik" "${cairn_data_dir}/traefik/dynamic"

if [ ! -f "$cairn_config" ]; then
	cat > "$cairn_config" <<'EOF'
{
  "containerd_socket": "/run/containerd/containerd.sock",
  "nerdctl_bin": "/usr/local/bin/nerdctl",
  "data_dir": "/var/lib/cairn",
  "rqlite_addr": "http://127.0.0.1:4001",
  "web_addr": ":8080",
  "auth_session_ttl_hours": 168,
  "updater_poll_seconds": 5,
  "self_update_poll_seconds": 21600,
  "proxy_dynamic_dir": "/var/lib/cairn/traefik/dynamic",
  "proxy_network": "cairn-traefik",
  "flags": {
    "auth": true,
    "proxy": true,
    "self_update": false
  }
}
EOF
	chmod 0600 "$cairn_config"
fi

if [ ! -f "$traefik_config" ]; then
	cp "${project_dir}/docker/traefik/traefik.yml" "$traefik_config"
	chmod 0644 "$traefik_config"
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
export TRAEFIK_CONFIG="$traefik_config"
export CAIRN_WEB_PORT="$cairn_web_port"
export CAIRN_PULL_POLICY="$cairn_pull_policy"
export TRAEFIK_HTTP_PORT="$cairn_traefik_http_port"
export TRAEFIK_HTTPS_PORT="$cairn_traefik_https_port"
export CAIRN_IMAGE="$cairn_image"
export TRAEFIK_IMAGE="$traefik_image"

nerdctl --address "$containerd_socket" compose --project-name cairn \
	-f "${project_dir}/deploy/compose.yaml" up -d --pull "$cairn_pull_policy"
