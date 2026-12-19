module db

import x.json2

// ResourceSample is one gauge reading: CPU is milli-percent (100000 = one core).
pub struct ResourceSample {
pub:
	scope      string
	ts         i64
	cpu_milli  i64
	mem_bytes  u64
	resolution string
}

// ResourcePoint is one bucketed CPU/memory point.
pub struct ResourcePoint {
pub:
	ts        i64
	cpu_milli i64
	mem_bytes u64
}

// ResourceSeriesPoint is one bucketed point belonging to a scope.
pub struct ResourceSeriesPoint {
pub:
	scope     string
	ts        i64
	cpu_milli i64
	mem_bytes u64
}

// DiskSample is one gauge reading of container disk components.
pub struct DiskSample {
pub:
	scope          string
	ts             i64
	rootfs_bytes   u64
	writable_bytes u64
	mounts_bytes   u64
	resolution     string
}

// DiskPoint is one bucketed disk point.
pub struct DiskPoint {
pub:
	ts             i64
	rootfs_bytes   u64
	writable_bytes u64
	mounts_bytes   u64
}

// DiskSeriesPoint is one bucketed point belonging to a scope.
pub struct DiskSeriesPoint {
pub:
	scope          string
	ts             i64
	rootfs_bytes   u64
	writable_bytes u64
	mounts_bytes   u64
}

pub fn (mut c Client) record_resource_samples(samples []ResourceSample) ! {
	if samples.len == 0 {
		return
	}
	mut batch := [][]json2.Any{}
	for sample in samples {
		batch << statement('INSERT INTO resource_samples (scope, ts, cpu_milli, mem_bytes, resolution) VALUES (?, ?, ?, ?, ?)',
			[
				Param(sample.scope),
				Param(sample.ts),
				Param(sample.cpu_milli),
				Param(i64(sample.mem_bytes)),
				Param(sample.resolution),
			])
	}
	c.execute_batch(batch, true)!
}

pub fn (mut c Client) record_disk_samples(samples []DiskSample) ! {
	if samples.len == 0 {
		return
	}
	mut batch := [][]json2.Any{}
	for sample in samples {
		batch << statement('INSERT INTO disk_samples (scope, ts, rootfs_bytes, writable_bytes, mounts_bytes, resolution) VALUES (?, ?, ?, ?, ?, ?)',
			[
				Param(sample.scope),
				Param(sample.ts),
				Param(i64(sample.rootfs_bytes)),
				Param(i64(sample.writable_bytes)),
				Param(i64(sample.mounts_bytes)),
				Param(sample.resolution),
			])
	}
	c.execute_batch(batch, true)!
}

// resource_series_for_scopes averages gauge readings per scope and bucket.
pub fn (c Client) resource_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]ResourceSeriesPoint {
	if scopes.len == 0 {
		return []ResourceSeriesPoint{}
	}
	bucket := if bucket_seconds < 1 { i64(60) } else { bucket_seconds }
	marks, scope_params := scope_filter(scopes)
	mut params := [Param(bucket), Param(bucket)]
	params << scope_params
	params << Param(since)
	params << Param(bucket)
	rows := c.query('SELECT scope, (ts / ?) * ?, CAST(AVG(cpu_milli) AS INTEGER), CAST(AVG(mem_bytes) AS INTEGER) FROM resource_samples WHERE scope IN (${marks}) AND ts >= ? GROUP BY scope, (ts / ?) ORDER BY scope, 2',
		params)!
	mut points := []ResourceSeriesPoint{cap: rows.values.len}
	for row in rows.values {
		if row.len != 4 {
			continue
		}
		points << ResourceSeriesPoint{
			scope:     text(row[0])
			ts:        row[1].int()
			cpu_milli: row[2].int()
			mem_bytes: u64(row[3].int())
		}
	}
	return points
}

// disk_series_for_scopes averages disk components per scope and bucket.
pub fn (c Client) disk_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]DiskSeriesPoint {
	if scopes.len == 0 {
		return []DiskSeriesPoint{}
	}
	bucket := if bucket_seconds < 1 { i64(60) } else { bucket_seconds }
	marks, scope_params := scope_filter(scopes)
	mut params := [Param(bucket), Param(bucket)]
	params << scope_params
	params << Param(since)
	params << Param(bucket)
	rows := c.query('SELECT scope, (ts / ?) * ?, CAST(AVG(rootfs_bytes) AS INTEGER), CAST(AVG(writable_bytes) AS INTEGER), CAST(AVG(mounts_bytes) AS INTEGER) FROM disk_samples WHERE scope IN (${marks}) AND ts >= ? GROUP BY scope, (ts / ?) ORDER BY scope, 2',
		params)!
	mut points := []DiskSeriesPoint{cap: rows.values.len}
	for row in rows.values {
		if row.len != 5 {
			continue
		}
		points << DiskSeriesPoint{
			scope:          text(row[0])
			ts:             row[1].int()
			rootfs_bytes:   u64(row[2].int())
			writable_bytes: u64(row[3].int())
			mounts_bytes:   u64(row[4].int())
		}
	}
	return points
}

pub fn (c Client) resource_first_ts() !i64 {
	return c.min_ts('resource_samples')
}

pub fn (c Client) disk_first_ts() !i64 {
	return c.min_ts('disk_samples')
}

fn (c Client) min_ts(table string) !i64 {
	rows := c.query('SELECT MIN(ts) FROM ${table}', [])!
	if rows.values.len == 0 || rows.values[0].len == 0 {
		return i64(0)
	}
	value := rows.values[0][0]
	if value is json2.Null {
		return i64(0)
	}
	return value.int()
}

// rollup_resource_samples folds older readings into bucket averages.
pub fn (mut c Client) rollup_resource_samples(cutoff i64, bucket_seconds i64, from_resolution string, to_resolution string) ! {
	rows := c.query('SELECT scope, (ts / ?) * ?, CAST(AVG(cpu_milli) AS INTEGER), CAST(AVG(mem_bytes) AS INTEGER) FROM resource_samples WHERE resolution = ? AND ts < ? GROUP BY scope, (ts / ?) ORDER BY 1, 2',
		[
			Param(bucket_seconds),
			Param(bucket_seconds),
			Param(from_resolution),
			Param(cutoff),
			Param(bucket_seconds),
		])!
	if rows.values.len == 0 {
		return
	}
	mut batch := [][]json2.Any{}
	for row in rows.values {
		batch << statement('INSERT INTO resource_samples (scope, ts, cpu_milli, mem_bytes, resolution) VALUES (?, ?, ?, ?, ?)',
			[
				Param(text(row[0])),
				Param(row[1].int()),
				Param(row[2].int()),
				Param(row[3].int()),
				Param(to_resolution),
			])
	}
	batch << statement('DELETE FROM resource_samples WHERE resolution = ? AND ts < ?', [
		Param(from_resolution),
		Param(cutoff),
	])
	c.execute_batch(batch, true)!
}

// rollup_disk_samples folds older readings into bucket averages.
pub fn (mut c Client) rollup_disk_samples(cutoff i64, bucket_seconds i64, from_resolution string, to_resolution string) ! {
	rows := c.query('SELECT scope, (ts / ?) * ?, CAST(AVG(rootfs_bytes) AS INTEGER), CAST(AVG(writable_bytes) AS INTEGER), CAST(AVG(mounts_bytes) AS INTEGER) FROM disk_samples WHERE resolution = ? AND ts < ? GROUP BY scope, (ts / ?) ORDER BY 1, 2',
		[
			Param(bucket_seconds),
			Param(bucket_seconds),
			Param(from_resolution),
			Param(cutoff),
			Param(bucket_seconds),
		])!
	if rows.values.len == 0 {
		return
	}
	mut batch := [][]json2.Any{}
	for row in rows.values {
		batch << statement('INSERT INTO disk_samples (scope, ts, rootfs_bytes, writable_bytes, mounts_bytes, resolution) VALUES (?, ?, ?, ?, ?, ?)',
			[
				Param(text(row[0])),
				Param(row[1].int()),
				Param(row[2].int()),
				Param(row[3].int()),
				Param(row[4].int()),
				Param(to_resolution),
			])
	}
	batch << statement('DELETE FROM disk_samples WHERE resolution = ? AND ts < ?', [
		Param(from_resolution),
		Param(cutoff),
	])
	c.execute_batch(batch, true)!
}
