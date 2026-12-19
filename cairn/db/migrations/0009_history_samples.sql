CREATE TABLE IF NOT EXISTS resource_samples (
	scope TEXT NOT NULL,
	ts INTEGER NOT NULL,
	cpu_milli INTEGER NOT NULL,
	mem_bytes INTEGER NOT NULL,
	resolution TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_resource_samples_scope_ts ON resource_samples(scope, ts);
CREATE TABLE IF NOT EXISTS disk_samples (
	scope TEXT NOT NULL,
	ts INTEGER NOT NULL,
	rootfs_bytes INTEGER NOT NULL,
	writable_bytes INTEGER NOT NULL,
	mounts_bytes INTEGER NOT NULL,
	resolution TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_disk_samples_scope_ts ON disk_samples(scope, ts);
