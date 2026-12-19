module updater

fn test_counter_delta_handles_new_and_reset_counters() {
	mut previous := map[string]NetworkCounters{}
	mut rx, tx := counter_delta(mut previous, 'ctr:a', 100, 50)
	assert rx == 0 && tx == 0
	rx, tx = counter_delta(mut previous, 'ctr:a', 250, 130)
	assert rx == 150 && tx == 80
	rx, tx = counter_delta(mut previous, 'ctr:a', 30, 10)
	assert rx == 30 && tx == 10
}

fn test_cpu_milli_between_scales_and_clamps() {
	// Half a core over the interval is 50,000 milli-percent (50%).
	assert cpu_milli_between(1000000, 1500000, 1000000.0) == 50000
	assert cpu_milli_between(0, 1000000, 1000000.0) == 100000
	assert cpu_milli_between(500000, 100000, 1000000.0) == 0
	assert cpu_milli_between(0, 1000000, 0.0) == 0
}
