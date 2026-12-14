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
