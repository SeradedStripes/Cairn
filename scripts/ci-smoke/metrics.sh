# Metrics stage for the CI smoke test.
# Loads every metrics page and live fragment, and checks the footer stamp.

metrics_overview=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/metrics")
if ! printf '%s' "$metrics_overview" | grep -q 'CPU usage' \
	|| ! printf '%s' "$metrics_overview" | grep -q 'data-load-time' \
	|| printf '%s' "$metrics_overview" | grep -Fq '{{load_time}}'; then
	echo 'cairn integration: metrics overview did not render with a stamped footer' >&2
	exit 1
fi

metrics_resources=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/metrics/resources")
if ! printf '%s' "$metrics_resources" | grep -q 'System (host only)' \
	|| ! printf '%s' "$metrics_resources" | grep -q 'ci-smoke'; then
	echo 'cairn integration: resource usage did not list the smoke app' >&2
	exit 1
fi

metrics_network=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/metrics/network")
if ! printf '%s' "$metrics_network" | grep -q 'Server network' \
	|| ! printf '%s' "$metrics_network" | grep -q 'Live download'; then
	echo 'cairn integration: network usage page did not render' >&2
	exit 1
fi

metrics_live=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/metrics/live")
if ! printf '%s' "$metrics_live" | grep -q 'CPU usage'; then
	echo 'cairn integration: metrics live fragment did not render' >&2
	exit 1
fi

resources_live=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/metrics/resources/live")
if ! printf '%s' "$resources_live" | grep -q 'System (host only)'; then
	echo 'cairn integration: resources live fragment did not render' >&2
	exit 1
fi

network_live=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/metrics/network/live")
if ! printf '%s' "$network_live" | grep -q 'Server network'; then
	echo 'cairn integration: network live fragment did not render' >&2
	exit 1
fi

metrics_disk=$(curl -fsS --max-time 15 -b "$cookie_file" "${web_addr}/metrics/disk")
if ! printf '%s' "$metrics_disk" | grep -q 'Disk Usage' \
	|| ! printf '%s' "$metrics_disk" | grep -q 'ci-smoke'; then
	echo 'cairn integration: disk usage page did not list the smoke app' >&2
	exit 1
fi
if printf '%s' "$metrics_disk" | grep -q '<td>Cairn</td><td>0 B</td>'; then
	echo 'cairn integration: disk usage measured nothing for Cairn' >&2
	exit 1
fi

metrics_resources_week=$(curl -fsS --max-time 10 -b "$cookie_file" "${web_addr}/metrics/resources?range=7d")
if ! printf '%s' "$metrics_resources_week" | grep -q 'System (host only)'; then
	echo 'cairn integration: ranged resource usage page did not render' >&2
	exit 1
fi

metrics_disk_week=$(curl -fsS --max-time 15 -b "$cookie_file" "${web_addr}/metrics/disk?range=7d")
if ! printf '%s' "$metrics_disk_week" | grep -q 'Disk Usage'; then
	echo 'cairn integration: ranged disk usage page did not render' >&2
	exit 1
fi

echo 'cairn integration: metrics pages and live fragments rendered'
