module metrics

import containerd
import db

fn test_format_bytes() {
	assert format_bytes(0) == '0 B'
	assert format_bytes(512) == '512 B'
	assert format_bytes(2048) == '2.0 KiB'
	assert format_bytes(1048576) == '1.0 MiB'
	assert format_bytes(1073741824) == '1.0 GiB'
	assert format_rate(2048) == '2.0 KiB/s'
}

fn test_parse_percent_and_mem_usage() {
	assert parse_percent('12.5%') == 12.5
	assert parse_percent(' 0.0% ') == 0.0
	assert parse_mem_usage('100MiB / 1GiB') == 100 * 1048576
	assert parse_mem_usage('1.5GiB / 16GiB') == u64(1.5 * 1073741824)
	assert parse_mem_usage('512KiB / 1GiB') == 512 * 1024
	assert parse_mem_usage('0B / 0B') == 0
	assert parse_mem_usage('garbage') == 0
}

fn test_resolve_stat_name_by_id_prefix() {
	name_by_id := {
		'abc123def456': 'cairn-app1-web-1'
	}
	truncated := containerd.ContainerStats{ id: 'abc123', name: 'cairn-app1' }
	assert resolve_stat_name(truncated, name_by_id) == 'cairn-app1-web-1'
	unknown := containerd.ContainerStats{ id: 'zzz999', name: '/other' }
	assert resolve_stat_name(unknown, name_by_id) == 'other'
}

fn test_live_rates() {
	samples := [
		db.NetworkSample{ ts: 120, rx_delta: 6000, tx_delta: 3000 },
		db.NetworkSample{ ts: 60, rx_delta: 6000, tx_delta: 3000 },
	]
	down, up := live_rates(samples)
	assert down == 100.0
	assert up == 50.0
	down_empty, _ := live_rates([])
	assert down_empty == 0.0
}

fn test_range_bounds() {
	since, bucket := range_bounds('24h', 1000000, 0)
	assert since == 1000000 - 86400
	assert bucket == 300
	since7, bucket7 := range_bounds('7d', 1000000, 0)
	assert since7 == 1000000 - 7 * 86400
	assert bucket7 == 3600
	assert is_short_range('24h')
	assert is_short_range('7d')
	assert !is_short_range('30d')
}

fn test_aggregate_disk_attributes_containers() {
	apps := [db.AppSummary{ uid: 'app1', name: 'Demo' }]
	services_by_app := {
		'app1': [db.Service{ uid: 'svc1', app_uid: 'app1', name: 'web' }]
	}
	svc_by_uid := {
		'svc1': db.Service{ uid: 'svc1', app_uid: 'app1', name: 'web' }
	}
	containers := [
		containerd.ContainerDiskUsage{
			name:           'cairn-app1-web-1'
			rootfs_bytes:   104857600
			writable_bytes: 10485760
			writable_known: true
			mounts:         [
				containerd.MountUsage{ source: '/host/data', destination: '/data', typ: 'bind', size_bytes: 52428800 },
			]
		},
		containerd.ContainerDiskUsage{ name: 'cairn-traefik', rootfs_bytes: 20971520 },
		containerd.ContainerDiskUsage{ name: 'other-tool', rootfs_bytes: 5242880, writable_bytes: 1048576, writable_known: true },
	]
	rows, totals := aggregate_disk(DiskInput{
		apps:            apps
		services_by_app: services_by_app
		svc_by_uid:      svc_by_uid
		containers:      containers
		images:          [containerd.ImageUsage{ id: 'i1', name: 'nginx:alpine', size_bytes: 209715200 }]
	})
	assert rows[0].uid == 'app1' && rows[0].label == 'Demo'
	assert rows[0].scope == 'app1'
	assert rows[0].services[0].scope == 'svc:svc1'
	assert rows[0].rootfs == 104857600 && rows[0].writable == 10485760
	assert rows[0].mounts == 52428800 && rows[0].total == 157286400
	assert rows[0].services[0].name == 'web'
	assert rows[0].services[0].containers[0].contains('/data')
	assert rows[1].label == 'Cairn' && rows[1].rootfs == 20971520
	assert rows[2].label == 'Unmanaged' && rows[2].total == 5242880
	assert totals.images == 209715200
	assert totals.rootfs == 104857600 + 20971520 + 5242880
	assert totals.mounts == 52428800
}

fn test_aggregate_resources_prefers_cgroup_usage() {
	apps := [db.AppSummary{ uid: 'app1', name: 'Demo' }]
	services_by_app := {
		'app1': [db.Service{ uid: 'svc1', app_uid: 'app1', name: 'web' }]
	}
	svc_by_uid := {
		'svc1': db.Service{ uid: 'svc1', app_uid: 'app1', name: 'web' }
	}
	stats := [
		containerd.ContainerStats{ id: 'a1', name: 'cairn-app1-web-1', cpu_percent: '99.0%', mem_usage: '900MiB / 1GiB' },
	]
	host := HostMetrics{ cpu_percent: 100.0, cores: 8, mem_used: 1073741824, mem_total: 1073741824 }
	rows := aggregate_resources(AggregateInput{
		apps:            apps
		services_by_app: services_by_app
		svc_by_uid:      svc_by_uid
		stats:           stats
		name_by_id:      map[string]string{}
		cgroup:          [
			containerd.ContainerUsage{ name: 'cairn-app1-web-1', cpu_percent: 20.0, mem_working_set: 209715200 },
			containerd.ContainerUsage{ name: 'cairn-traefik', cpu_percent: 5.0, mem_working_set: 52428800 },
		]
		has_cgroup:      true
	}, host)
	assert rows[0].cpu == 75.0
	assert rows[0].mem == 1073741824 - 262144000
	assert rows[1].label == 'Demo'
	assert rows[1].cpu == 20.0
	assert rows[1].mem == 209715200
	assert rows[2].label == 'Cairn'
	assert rows[2].cpu == 5.0
}

fn test_aggregate_resources_residual_and_cairn_row() {
	apps := [db.AppSummary{ uid: 'app1', name: 'Demo' }]
	services_by_app := {
		'app1': [db.Service{ uid: 'svc1', app_uid: 'app1', name: 'web' }]
	}
	svc_by_uid := {
		'svc1': db.Service{ uid: 'svc1', app_uid: 'app1', name: 'web' }
	}
	stats := [
		containerd.ContainerStats{ id: 'a1', name: 'cairn-app1-web-1', cpu_percent: '10.0%', mem_usage: '100MiB / 1GiB' },
		containerd.ContainerStats{ id: 'b2', name: 'cairn-traefik', cpu_percent: '5.0%', mem_usage: '50MiB / 1GiB' },
		containerd.ContainerStats{ id: 'c3', name: 'other-tool', cpu_percent: '2.0%', mem_usage: '25MiB / 1GiB' },
	]
	host := HostMetrics{ cpu_percent: 100.0, cores: 8, mem_used: 1073741824, mem_total: 1073741824 }
	rows := aggregate_resources(AggregateInput{
		apps:            apps
		services_by_app: services_by_app
		svc_by_uid:      svc_by_uid
		stats:           stats
		name_by_id:      map[string]string{}
	}, host)
	assert rows[0].label == 'System (host only)'
	assert rows[0].scope == 'system'
	assert rows[0].cpu == 83.0
	assert rows[0].mem == 1073741824 - (175 * 1048576)
	assert rows[1].label == 'Demo'
	assert rows[1].cpu == 10.0
	assert rows[1].mem == 100 * 1048576
	assert rows[1].services[0].name == 'web'
	assert rows[1].scope == 'app1'
	assert rows[1].services[0].scope == 'svc:svc1'
	assert rows[2].services[0].scope == 'ctr:cairn-traefik'
	assert rows[2].label == 'Cairn'
	assert rows[2].cpu == 5.0
	assert rows[3].label == 'Unmanaged'
	assert rows[3].mem == 25 * 1048576
}
