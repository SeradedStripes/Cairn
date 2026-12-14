module db

import x.json2

pub struct NetworkSample {
pub:
	scope      string
	ts         i64
	rx_delta   u64
	tx_delta   u64
	resolution string
}

pub struct NetworkPoint {
pub:
	ts i64
	rx u64
	tx u64
}

// attribute_container maps a container name to its owning app UID.
// Rolling candidates are cairn-<service-uid>-<deployment-uid>.
// Compose containers are cairn-<app-uid>-<service>-<index>.
pub fn attribute_container(name string, svc_app map[string]string, app_uids map[string]bool) string {
	if !name.starts_with('cairn-') {
		return ''
	}
	rest := name[6..]
	if rest.len <= 26 {
		return ''
	}
	candidate := rest[..26]
	if rest[26] == `-` {
		app_uid := svc_app[candidate] or { '' }
		if app_uid != '' {
			return app_uid
		}
	}
	if app_uids[candidate] {
		return candidate
	}
	return ''
}

pub fn (mut c Client) record_network_samples(samples []NetworkSample) ! {
	if samples.len == 0 {
		return
	}
	mut batch := [][]json2.Any{}
	for sample in samples {
		batch << statement('INSERT INTO network_samples (scope, ts, rx_delta, tx_delta, resolution) VALUES (?, ?, ?, ?, ?)',
			[
				Param(sample.scope),
				Param(sample.ts),
				Param(i64(sample.rx_delta)),
				Param(i64(sample.tx_delta)),
				Param(sample.resolution),
			])
	}
	c.execute_batch(batch, true)!
}

pub fn (c Client) network_totals(scope string, since i64) !(u64, u64) {
	rows := c.query('SELECT COALESCE(SUM(rx_delta), 0), COALESCE(SUM(tx_delta), 0) FROM network_samples WHERE scope = ? AND ts >= ?',
		[
			Param(scope),
			Param(since),
		])!
	if rows.values.len == 0 || rows.values[0].len < 2 {
		return u64(0), u64(0)
	}
	return u64(rows.values[0][0].int()), u64(rows.values[0][1].int())
}

pub fn (c Client) network_series(scope string, since i64, bucket_seconds i64) ![]NetworkPoint {
	bucket := if bucket_seconds < 1 { i64(60) } else { bucket_seconds }
	rows := c.query('SELECT (ts / ?) * ?, COALESCE(SUM(rx_delta), 0), COALESCE(SUM(tx_delta), 0) FROM network_samples WHERE scope = ? AND ts >= ? GROUP BY (ts / ?) ORDER BY 1',
		[
			Param(bucket),
			Param(bucket),
			Param(scope),
			Param(since),
			Param(bucket),
		])!
	mut points := []NetworkPoint{cap: rows.values.len}
	for row in rows.values {
		if row.len != 3 {
			continue
		}
		points << NetworkPoint{
			ts: row[0].int()
			rx: u64(row[1].int())
			tx: u64(row[2].int())
		}
	}
	return points
}

pub fn (c Client) network_latest(scope string, limit int) ![]NetworkSample {
	rows := c.query('SELECT scope, ts, rx_delta, tx_delta, resolution FROM network_samples WHERE scope = ? ORDER BY ts DESC LIMIT ?',
		[
			Param(scope),
			Param(limit),
		])!
	return network_samples_from_rows(rows.values)!
}

pub fn (c Client) network_first_ts(scope string) !i64 {
	rows := c.query('SELECT MIN(ts) FROM network_samples WHERE scope = ?', [Param(scope)])!
	if rows.values.len == 0 || rows.values[0].len == 0 {
		return i64(0)
	}
	value := rows.values[0][0]
	if value is json2.Null {
		return i64(0)
	}
	return value.int()
}

// rollup_network_samples folds older samples into coarser buckets.
// Buckets are written and raw rows deleted in one transaction.
pub fn (mut c Client) rollup_network_samples(cutoff i64, bucket_seconds i64, from_resolution string, to_resolution string) ! {
	rows := c.query('SELECT scope, (ts / ?) * ?, COALESCE(SUM(rx_delta), 0), COALESCE(SUM(tx_delta), 0) FROM network_samples WHERE resolution = ? AND ts < ? GROUP BY scope, (ts / ?) ORDER BY 1, 2',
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
		scope := text(row[0])
		bucket_ts := row[1].int()
		batch << statement('INSERT INTO network_samples (scope, ts, rx_delta, tx_delta, resolution) VALUES (?, ?, ?, ?, ?)',
			[
				Param(scope),
				Param(bucket_ts),
				Param(row[2].int()),
				Param(row[3].int()),
				Param(to_resolution),
			])
	}
	batch << statement('DELETE FROM network_samples WHERE resolution = ? AND ts < ?', [
		Param(from_resolution),
		Param(cutoff),
	])
	c.execute_batch(batch, true)!
}

fn network_samples_from_rows(rows [][]json2.Any) ![]NetworkSample {
	mut samples := []NetworkSample{cap: rows.len}
	for row in rows {
		if row.len != 5 {
			continue
		}
		samples << NetworkSample{
			scope:      text(row[0])
			ts:         row[1].int()
			rx_delta:   u64(row[2].int())
			tx_delta:   u64(row[3].int())
			resolution: text(row[4])
		}
	}
	return samples
}
