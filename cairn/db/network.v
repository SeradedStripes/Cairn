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

// NetworkTotals is one scope's summed transfers in a range.
pub struct NetworkTotals {
pub:
	scope string
	down  u64
	up    u64
}

// NetworkSeriesPoint is one bucketed point belonging to a scope.
pub struct NetworkSeriesPoint {
pub:
	scope string
	ts    i64
	rx    u64
	tx    u64
}

// attribute_container maps a container name to its owning app UID.
// Rolling candidates are cairn-<service-uid>-<deployment-uid>.
// Compose containers are cairn-<app-uid>-<service>-<index>.
pub fn attribute_container(name string, svc_app map[string]string, app_uids map[string]bool) string {
	if !name.starts_with('cairn-') {
		return ''
	}
	rest := name[6..]
	for svc_uid, app_uid in svc_app {
		if rest.starts_with(svc_uid + '-') {
			return app_uid
		}
	}
	for app_uid in app_uids.keys() {
		if rest.starts_with(app_uid + '-') {
			return app_uid
		}
	}
	return ''
}

// attribute_service maps a container name to its app UID, service UID, and service name.
pub fn attribute_service(name string, svc_by_uid map[string]Service, services_by_app map[string][]Service, app_uids map[string]bool) (string, string, string) {
	if !name.starts_with('cairn-') {
		return '', '', ''
	}
	rest := name[6..]
	for svc_uid, service in svc_by_uid {
		if rest.starts_with(svc_uid + '-') {
			return service.app_uid, svc_uid, service.name
		}
	}
	for app_uid in app_uids.keys() {
		prefix := app_uid + '-'
		if !rest.starts_with(prefix) {
			continue
		}
		remainder := rest[prefix.len..]
		for service in services_by_app[app_uid] or { []Service{} } {
			if remainder.starts_with(service.name + '-') {
				return app_uid, service.uid, service.name
			}
		}
		mut label := remainder
		last_dash := remainder.last_index('-') or { -1 }
		if last_dash > 0 {
			suffix := remainder[last_dash + 1..]
			if suffix != '' && suffix.int().str() == suffix {
				label = remainder[..last_dash]
			}
		}
		return app_uid, '', label
	}
	return '', '', ''
}

pub fn (c Client) network_scopes_with_prefix(prefix string) ![]string {
	rows := c.query('SELECT DISTINCT scope FROM network_samples WHERE scope LIKE ? ORDER BY scope',
		[Param(prefix + '%')])!
	mut scopes := []string{cap: rows.values.len}
	for row in rows.values {
		if row.len > 0 {
			scopes << text(row[0])
		}
	}
	return scopes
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

// network_totals_for_scopes sums transfers per scope in one grouped query.
pub fn (c Client) network_totals_for_scopes(scopes []string, since i64) ![]NetworkTotals {
	if scopes.len == 0 {
		return []NetworkTotals{}
	}
	marks, mut params := scope_filter(scopes)
	params << Param(since)
	rows := c.query('SELECT scope, COALESCE(SUM(rx_delta), 0), COALESCE(SUM(tx_delta), 0) FROM network_samples WHERE scope IN (${marks}) AND ts >= ? GROUP BY scope',
		params)!
	mut totals := []NetworkTotals{cap: rows.values.len}
	for row in rows.values {
		if row.len != 3 {
			continue
		}
		totals << NetworkTotals{
			scope: text(row[0])
			down:  u64(row[1].int())
			up:    u64(row[2].int())
		}
	}
	return totals
}

// network_series_for_scopes returns bucketed points for many scopes in one grouped query.
pub fn (c Client) network_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]NetworkSeriesPoint {
	if scopes.len == 0 {
		return []NetworkSeriesPoint{}
	}
	bucket := if bucket_seconds < 1 { i64(60) } else { bucket_seconds }
	marks, scope_params := scope_filter(scopes)
	mut params := [Param(bucket), Param(bucket)]
	params << scope_params
	params << Param(since)
	params << Param(bucket)
	rows := c.query('SELECT scope, (ts / ?) * ?, COALESCE(SUM(rx_delta), 0), COALESCE(SUM(tx_delta), 0) FROM network_samples WHERE scope IN (${marks}) AND ts >= ? GROUP BY scope, (ts / ?) ORDER BY scope, 2',
		params)!
	mut points := []NetworkSeriesPoint{cap: rows.values.len}
	for row in rows.values {
		if row.len != 4 {
			continue
		}
		points << NetworkSeriesPoint{
			scope: text(row[0])
			ts:    row[1].int()
			rx:    u64(row[2].int())
			tx:    u64(row[3].int())
		}
	}
	return points
}

// network_recent_for_scopes returns recent samples for many scopes, newest first per scope.
pub fn (c Client) network_recent_for_scopes(scopes []string, since i64) ![]NetworkSample {
	if scopes.len == 0 {
		return []NetworkSample{}
	}
	marks, mut params := scope_filter(scopes)
	params << Param(since)
	rows := c.query('SELECT scope, ts, rx_delta, tx_delta, resolution FROM network_samples WHERE scope IN (${marks}) AND ts >= ? ORDER BY scope, ts DESC',
		params)!
	return network_samples_from_rows(rows.values)!
}

fn scope_filter(scopes []string) (string, []Param) {
	mut marks := []string{cap: scopes.len}
	mut params := []Param{cap: scopes.len}
	for scope in scopes {
		marks << '?'
		params << Param(scope)
	}
	return marks.join(', '), params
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
