CREATE TABLE IF NOT EXISTS network_samples (
	scope TEXT NOT NULL,
	ts INTEGER NOT NULL,
	rx_delta INTEGER NOT NULL DEFAULT 0,
	tx_delta INTEGER NOT NULL DEFAULT 0,
	resolution TEXT NOT NULL DEFAULT 'raw'
);

CREATE INDEX IF NOT EXISTS idx_network_samples_scope_ts ON network_samples(scope, ts);
