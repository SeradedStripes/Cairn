module metrics

import containerd
import db

pub struct DiskRow {
pub mut:
	uid      string
	scope    string
	label    string
	rootfs   u64
	writable u64
	mounts   u64
	total    u64
	services []DiskServiceRow
	points   []db.DiskPoint
}

pub struct DiskServiceRow {
pub mut:
	scope      string
	name       string
	rootfs     u64
	writable   u64
	mounts     u64
	total      u64
	containers []string
	points     []db.DiskPoint
}

// DiskTotals sums measured disk usage across every scope.
pub struct DiskTotals {
pub mut:
	rootfs   u64
	writable u64
	mounts   u64
	images   u64
}

// DiskInput carries everything disk aggregation needs.
pub struct DiskInput {
pub:
	apps            []db.AppSummary
	services_by_app map[string][]db.Service
	svc_by_uid      map[string]db.Service
	containers      []containerd.ContainerDiskUsage
	images          []containerd.ImageUsage
	points_by_scope map[string][]db.DiskPoint
}

// aggregate_disk attributes container disk usage to apps, Cairn, and unmanaged.
pub fn aggregate_disk(input DiskInput) ([]DiskRow, DiskTotals) {
	mut app_uids := map[string]bool{}
	for app in input.apps {
		app_uids[app.uid] = true
	}
	mut totals := DiskTotals{}
	for image in input.images {
		totals.images += image.size_bytes
	}
	mut by_app := map[string][]DiskServiceRow{}
	mut by_service := map[string]int{}
	mut cairn_rows := []DiskServiceRow{}
	mut unmanaged_rows := []DiskServiceRow{}
	for usage in input.containers {
		mut mounts_bytes := u64(0)
		for mount in usage.mounts {
			mounts_bytes += mount.size_bytes
		}
		totals.rootfs += usage.rootfs_bytes
		totals.writable += usage.writable_bytes
		totals.mounts += mounts_bytes
		if usage.name in ['cairn', 'cairn-traefik', 'cairn-traefik-next', 'cairn-update-runner'] {
			cairn_rows << disk_service_row('ctr:${usage.name}', usage.name, usage, mounts_bytes)
			continue
		}
		app_uid, svc_uid, svc_name := db.attribute_service(usage.name, input.svc_by_uid,
			input.services_by_app, app_uids)
		if app_uid == '' {
			unmanaged_rows << disk_service_row('ctr:${usage.name}', usage.name, usage, mounts_bytes)
			continue
		}
		key := '${app_uid}|${svc_name}'
		if idx := by_service[key] {
			mut row := by_app[app_uid][idx]
			row.rootfs += usage.rootfs_bytes
			row.writable += usage.writable_bytes
			row.mounts += mounts_bytes
			row.total += usage.rootfs_bytes + mounts_bytes
			row.containers << disk_container_line(usage, mounts_bytes)
			by_app[app_uid][idx] = row
		} else {
			by_service[key] = (by_app[app_uid] or { []DiskServiceRow{} }).len
			by_app[app_uid] << disk_service_row('svc:${svc_uid}', if svc_name != '' {
				svc_name
			} else {
				usage.name
			}, usage, mounts_bytes)
		}
	}
	mut rows := []DiskRow{cap: input.apps.len + 2}
	for app in input.apps {
		rows << make_disk_row(app.uid, app.uid, app.name, by_app[app.uid] or { []DiskServiceRow{} })
	}
	rows << make_disk_row('', 'cairn', 'Cairn', cairn_rows)
	rows << make_disk_row('', 'unmanaged', 'Unmanaged', unmanaged_rows)
	for i in 0 .. rows.len {
		rows[i].points = input.points_by_scope[rows[i].scope] or { []db.DiskPoint{} }
		for j in 0 .. rows[i].services.len {
			scope := rows[i].services[j].scope
			rows[i].services[j].points = input.points_by_scope[scope] or { []db.DiskPoint{} }
		}
	}
	return rows, totals
}

fn make_disk_row(uid string, scope string, label string, services []DiskServiceRow) DiskRow {
	mut row := DiskRow{
		uid:      uid
		scope:    scope
		label:    label
		services: services
	}
	for service in services {
		row.rootfs += service.rootfs
		row.writable += service.writable
		row.mounts += service.mounts
		row.total += service.total
	}
	return row
}

fn disk_service_row(scope string, name string, usage containerd.ContainerDiskUsage, mounts_bytes u64) DiskServiceRow {
	return DiskServiceRow{
		scope:      scope
		name:       name
		rootfs:     usage.rootfs_bytes
		writable:   usage.writable_bytes
		mounts:     mounts_bytes
		total:      usage.rootfs_bytes + mounts_bytes
		containers: [disk_container_line(usage, mounts_bytes)]
	}
}

fn disk_container_line(usage containerd.ContainerDiskUsage, mounts_bytes u64) string {
	mut line := '${usage.name}: rootfs ${format_bytes(usage.rootfs_bytes)}'
	if usage.writable_known {
		line += ' · writable ${format_bytes(usage.writable_bytes)}'
	}
	line += ' · mounts ${format_bytes(mounts_bytes)}'
	for mount in usage.mounts {
		line += '\n${mount.destination} ← ${mount.source} (${format_bytes(mount.size_bytes)})'
	}
	for measurement_error in usage.errors {
		line += '\n${measurement_error}'
	}
	return line
}
