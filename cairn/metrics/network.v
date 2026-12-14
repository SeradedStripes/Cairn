module metrics

import db

pub struct NetworkScopeData {
pub mut:
	label      string
	down_rate  f64
	up_rate    f64
	total_down u64
	total_up   u64
	points     []db.NetworkPoint
	services   []NetworkServiceData
}

pub struct NetworkServiceData {
pub:
	label      string
	down_rate  f64
	up_rate    f64
	total_down u64
	total_up   u64
	points     []db.NetworkPoint
}

// live_rates derives bytes per second from the two most recent samples.
pub fn live_rates(samples []db.NetworkSample) (f64, f64) {
	if samples.len < 2 {
		return 0.0, 0.0
	}
	latest := samples[0]
	previous := samples[1]
	seconds := latest.ts - previous.ts
	if seconds <= 0 {
		return 0.0, 0.0
	}
	return f64(latest.rx_delta) / f64(seconds), f64(latest.tx_delta) / f64(seconds)
}

// range_bounds resolves a range key to a start time and bucket size in seconds.
pub fn range_bounds(range_key string, now i64, first_ts i64) (i64, i64) {
	match range_key {
		'7d' {
			return now - 7 * 86400, i64(3600)
		}
		'30d' {
			return now - 30 * 86400, i64(21600)
		}
		'90d' {
			return now - 90 * 86400, i64(86400)
		}
		'180d' {
			return now - 180 * 86400, i64(172800)
		}
		'365d' {
			return now - 365 * 86400, i64(604800)
		}
		'all' {
			span := now - first_ts
			mut bucket := (span + 119) / 120
			if bucket < 86400 {
				bucket = 86400
			}
			bucket = ((bucket + 86399) / 86400) * 86400
			return first_ts, bucket
		}
		else {
			return now - 86400, i64(300)
		}
	}
}

// is_short_range reports whether a range should use clock-time axis labels.
pub fn is_short_range(range_key string) bool {
	return range_key == '24h' || range_key == '7d'
}
