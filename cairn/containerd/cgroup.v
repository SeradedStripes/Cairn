module containerd

import os
import time

// ContainerUsage is one container's cgroup usage.
// CPU is core-normalized percent, so 100% means one whole core.
pub struct ContainerUsage {
pub mut:
	name            string
	cpu_percent     f64
	mem_working_set u64
}

// CgroupUsage is host-root cgroup usage plus every readable container.
// Available means at least the container readings are usable.
// MemAvailable and CpuAvailable report the host-root signals separately.
pub struct CgroupUsage {
pub mut:
	cpu_percent     f64
	mem_working_set u64
	containers      []ContainerUsage
	available       bool
	mem_available   bool
	cpu_available   bool
}

struct PidRef {
	name        string
	cgroup_path string
}

// ResourceCounter is one container's raw counters for interval sampling.
pub struct ResourceCounter {
pub mut:
	name           string
	cpu_usage_usec u64
	cpu_known      bool
	// cpu_rate_milli is a sampled CPU rate in milli-percent, from stats.
	// It is used only when raw cpu counters cannot be read for this container.
	cpu_rate_milli  i64
	cpu_rate_known  bool
	mem_working_set u64
	mem_known       bool
}

// ResourceCounters is raw host-root and per-container counters, read once.
pub struct ResourceCounters {
pub mut:
	containers     []ResourceCounter
	root_cpu_usec  u64
	root_mem       u64
	root_cpu_known bool
	root_mem_known bool
	available      bool
}

// cgroup_usage samples the host cgroup root and each running container.
// Cairn runs with pid host access, so /proc/1/root exposes the host tree.
pub fn (c Client) cgroup_usage() !CgroupUsage {
	started := time.now().unix_nano()
	containers := c.containers()!
	ps_ms := ms_since(started)
	refs, scan_ms, inspect_ms := c.locate_container_refs(containers)
	mut usage := sample_cgroup_usage(host_cgroup_root(), refs)
	usage = c.merge_stats_into_usage(containers, usage)
	sample_ms := ms_since(started) - ps_ms - scan_ms - inspect_ms
	total_ms := ms_since(started)
	if total_ms > 400 {
		eprintln('cairn containerd: cgroup_usage slow total=${total_ms}ms ps=${ps_ms}ms scan=${scan_ms}ms inspect=${inspect_ms}ms sample=${sample_ms}ms containers=${containers.len} located=${refs.len} available=${usage.available}')
	}
	return usage
}

// locate_container_refs maps containers to cgroup paths by matching container IDs in the cgroup filesystem.
// Containers not found by directory scan fall back to batched inspect.
fn (c Client) locate_container_refs(containers []Container) ([]PidRef, i64, i64) {
	started := time.now().unix_nano()
	mut path_by_name := scan_cgroup_dirs(containers)
	mut refs := []PidRef{cap: containers.len}
	mut missing := []string{cap: containers.len}
	for container in containers {
		name := container.name.trim_left('/')
		path := path_by_name[name] or { '' }
		if path != '' {
			refs << PidRef{ name: name, cgroup_path: path }
		} else {
			missing << name
		}
	}
	mut inspect_ms := i64(0)
	if missing.len > 0 {
		inspect_started := time.now().unix_nano()
		mut pid_by_name := c.container_pids(missing)
		for name in missing {
			if (pid_by_name[name] or { 0 }) > 0 {
				continue
			}
			pid := c.container_pid(name) or { 0 }
			if pid > 0 {
				pid_by_name[name] = pid
			}
		}
		for name in missing {
			pid := pid_by_name[name] or { 0 }
			if pid <= 0 {
				continue
			}
			path, ok := cgroup_path_for_pid(pid)
			if ok {
				refs << PidRef{ name: name, cgroup_path: path }
			}
		}
		inspect_ms = ms_since(inspect_started)
	}
	return refs, ms_since(started) - inspect_ms, inspect_ms
}

// resource_counters reads raw cpu.stat and memory counters once, without sampling.
pub fn (c Client) resource_counters() !ResourceCounters {
	containers := c.containers()!
	refs, _, _ := c.locate_container_refs(containers)
	mut counters := read_resource_counters(host_cgroup_root(), refs)
	counters = c.merge_stats_into_counters(containers, counters)
	return counters
}

fn read_resource_counters(root string, refs []PidRef) ResourceCounters {
	mut containers := []ResourceCounter{cap: refs.len}
	for container_ref in refs {
		dir := root + container_ref.cgroup_path
		mem, mem_ok := read_working_set(dir)
		cpu, cpu_ok := read_cpu_usage_usec(dir)
		if !mem_ok && !cpu_ok {
			continue
		}
		containers << ResourceCounter{
			name:            container_ref.name
			cpu_usage_usec:  cpu
			cpu_known:       cpu_ok
			mem_working_set: mem
			mem_known:       mem_ok
		}
	}
	root_cpu, root_cpu_ok := read_cpu_usage_usec(root)
	root_mem, root_mem_ok := read_working_set(root)
	return ResourceCounters{
		containers:     containers
		root_cpu_usec:  root_cpu
		root_mem:       root_mem
		root_cpu_known: root_cpu_ok
		root_mem_known: root_mem_ok
		available:      containers.len > 0 || root_cpu_ok || root_mem_ok
	}
}

// stats_by_name indexes stats rows by full container name.
// Stats names can be truncated, so rows resolve through container IDs first.
fn stats_by_name(containers []Container, stats []ContainerStats) map[string]ContainerStats {
	mut by_name := map[string]ContainerStats{}
	for stat in stats {
		name := resolve_stats_name(stat, containers)
		if name != '' {
			by_name[name] = stat
		}
	}
	return by_name
}

fn resolve_stats_name(stat ContainerStats, containers []Container) string {
	if stat.id != '' {
		for container in containers {
			if container.id.starts_with(stat.id) {
				return container.name.trim_left('/')
			}
		}
	}
	return stat.name.trim_left('/')
}

// parse_stats_percent converts a stats CPU value such as 12.5% to milli-percent.
fn parse_stats_percent(value string) i64 {
	percent := value.trim_space().trim_right('%').f64()
	return i64(percent * 1000.0)
}

// parse_stats_mem returns the used side of a stats memory value in bytes.
fn parse_stats_mem(value string) u64 {
	return parse_size_human(value.all_before('/').trim_space())
}

fn usage_needs_stats(containers []Container, sampled []ContainerUsage) bool {
	mut sampled_names := map[string]bool{}
	for usage in sampled {
		sampled_names[usage.name.trim_left('/')] = true
	}
	for container in containers {
		if !sampled_names[container.name.trim_left('/')] {
			return true
		}
	}
	return false
}

// merge_stats_into_usage fills containers missing from a cgroup sample with stats values.
// Sampled values always win; stats only fill gaps and zero-memory entries.
fn merge_stats_into_usage(by_name map[string]ContainerStats, sampled []ContainerUsage) []ContainerUsage {
	mut result := sampled.clone()
	mut index_by_name := map[string]int{}
	for i, usage in result {
		index_by_name[usage.name.trim_left('/')] = i
	}
	for name, stat in by_name {
		mem := parse_stats_mem(stat.mem_usage)
		cpu_milli := parse_stats_percent(stat.cpu_percent)
		if idx := index_by_name[name] {
			mut usage := result[idx]
			if usage.mem_working_set == 0 && mem > 0 {
				usage.mem_working_set = mem
			}
			if usage.cpu_percent == 0.0 && cpu_milli > 0 {
				usage.cpu_percent = f64(cpu_milli) / 1000.0
			}
			result[idx] = usage
		} else {
			index_by_name[name] = result.len
			result << ContainerUsage{
				name:            name
				cpu_percent:     f64(cpu_milli) / 1000.0
				mem_working_set: mem
			}
		}
	}
	return result
}

fn (c Client) merge_stats_into_usage(containers []Container, usage CgroupUsage) CgroupUsage {
	if !usage_needs_stats(containers, usage.containers) {
		return usage
	}
	stats := c.container_stats() or { return usage }
	mut merged := usage
	merged.containers = merge_stats_into_usage(stats_by_name(containers, stats), usage.containers)
	if merged.containers.len > 0 {
		merged.available = true
	}
	return merged
}

fn counters_need_stats(containers []Container, counters []ResourceCounter) bool {
	mut by_name := map[string]ResourceCounter{}
	for counter in counters {
		by_name[counter.name.trim_left('/')] = counter
	}
	for container in containers {
		name := container.name.trim_left('/')
		counter := by_name[name] or { return true }
		if !counter.mem_known || (!counter.cpu_known && !counter.cpu_rate_known) {
			return true
		}
	}
	return false
}

// merge_stats_into_counters fills missing counters with stats values.
// Cgroup readings always win.
// Stats fill gaps so one unreadable signal does not zero out a container in history.
fn merge_stats_into_counters(by_name map[string]ContainerStats, counters []ResourceCounter) []ResourceCounter {
	mut result := counters.clone()
	mut index_by_name := map[string]int{}
	for i, counter in result {
		index_by_name[counter.name.trim_left('/')] = i
	}
	for name, stat in by_name {
		mem := parse_stats_mem(stat.mem_usage)
		cpu_milli := parse_stats_percent(stat.cpu_percent)
		if idx := index_by_name[name] {
			mut counter := result[idx]
			if !counter.mem_known {
				counter.mem_working_set = mem
				counter.mem_known = true
			}
			if !counter.cpu_known && !counter.cpu_rate_known {
				counter.cpu_rate_milli = cpu_milli
				counter.cpu_rate_known = true
			}
			result[idx] = counter
		} else {
			index_by_name[name] = result.len
			result << ResourceCounter{
				name:            name
				cpu_rate_milli:  cpu_milli
				cpu_rate_known:  true
				mem_working_set: mem
				mem_known:       true
			}
		}
	}
	return result
}

fn (c Client) merge_stats_into_counters(containers []Container, counters ResourceCounters) ResourceCounters {
	if !counters_need_stats(containers, counters.containers) {
		return counters
	}
	stats := c.container_stats() or { return counters }
	mut merged := counters
	merged.containers = merge_stats_into_counters(stats_by_name(containers, stats), counters.containers)
	if merged.containers.len > 0 {
		merged.available = true
	}
	return merged
}

fn host_cgroup_root() string {
	override := os.getenv('CAIRN_HOST_CGROUP_ROOT')
	if override != '' {
		return override.trim_right('/')
	}
	return '/proc/1/root/sys/fs/cgroup'
}

// scan_cgroup_dirs maps container names to cgroup paths by finding directories whose names contain the container ID.
fn scan_cgroup_dirs(containers []Container) map[string]string {
	mut found := map[string]string{}
	if containers.len == 0 {
		return found
	}
	root := host_cgroup_root()
	mut pending := []string{}
	pending << root
	mut depth := 0
	for pending.len > 0 && found.len < containers.len {
		mut next := []string{}
		for dir in pending {
			entries := os.ls(dir) or { continue }
			for entry in entries {
				if !is_cgroup_dir_entry(entry) {
					continue
				}
				child := dir + '/' + entry
				for container in containers {
					name := container.name.trim_left('/')
					if name in found {
						continue
					}
					if cgroup_dir_matches(entry, container.id) {
						// Store path relative to cgroup root.
						rel := if child.starts_with(root) {
							child[root.len..]
						} else {
							child
						}
						found[name] = if rel == '' { '/' } else { rel }
					}
				}
				// Only descend further when we still have containers to find.
				if found.len < containers.len && depth < 6 {
					next << child
				}
			}
		}
		pending = next.clone()
		depth++
	}
	return found
}

fn cgroup_path_for_pid(pid int) (string, bool) {
	content := os.read_file('/proc/${pid}/cgroup') or { return '', false }
	path := parse_cgroup_path(content)
	if path == '' || path == '/' {
		return '', false
	}
	return path, true
}

fn is_cgroup_dir_entry(name string) bool {
	if name == '' || name.starts_with('.') {
		return false
	}
	// cgroup control files are not directories we need to descend into.
	if name.starts_with('cgroup.') || name.starts_with('cpu.') || name.starts_with('memory.')
		|| name.starts_with('io.') || name.starts_with('pids.') || name.starts_with('rdma.') {
		return false
	}
	return true
}

// cgroup_dir_matches reports whether a cgroup directory name embeds the container ID.
fn cgroup_dir_matches(name string, container_id string) bool {
	if container_id == '' || name == '' {
		return false
	}
	if name.contains(container_id) {
		return true
	}
	// Handle short-vs-full ID forms (both directions) with a minimum length.
	return container_id.len >= 12 && name.len >= 12 && container_id.starts_with(name)
}

// sample_cgroup_usage reads working-set memory and CPU deltas under root.
fn sample_cgroup_usage(root string, refs []PidRef) CgroupUsage {
	mut first_by_name := map[string]u64{}
	mut first_ok_by_name := map[string]bool{}
	for container_ref in refs {
		usage, read_ok := read_cpu_usage_usec(root + container_ref.cgroup_path)
		first_by_name[container_ref.name] = usage
		first_ok_by_name[container_ref.name] = read_ok
	}
	root_first, root_first_ok := read_cpu_usage_usec(root)
	started := time.now().unix_nano()
	time.sleep(25 * time.millisecond)
	elapsed_us := f64(time.now().unix_nano() - started) / 1000.0
	root_second, root_second_ok := read_cpu_usage_usec(root)
	mut containers := []ContainerUsage{cap: refs.len}
	for container_ref in refs {
		dir := root + container_ref.cgroup_path
		mem, mem_ok := read_working_set(dir)
		if !mem_ok {
			continue
		}
		second, second_ok := read_cpu_usage_usec(dir)
		mut cpu := 0.0
		if first_ok_by_name[container_ref.name] && second_ok {
			cpu = cpu_percent_between(first_by_name[container_ref.name], second, elapsed_us)
		}
		containers << ContainerUsage{
			name:            container_ref.name
			cpu_percent:     cpu
			mem_working_set: mem
		}
	}
	root_mem, root_mem_ok := read_working_set(root)
	mut host_cpu := 0.0
	cpu_available := root_first_ok && root_second_ok
	if cpu_available {
		host_cpu = cpu_percent_between(root_first, root_second, elapsed_us)
	}
	available := containers.len > 0 || (refs.len == 0 && root_mem_ok)
	return CgroupUsage{
		cpu_percent:     host_cpu
		mem_working_set: root_mem
		containers:      containers
		available:       available
		mem_available:   root_mem_ok
		cpu_available:   cpu_available
	}
}

// read_working_set returns memory.current minus inactive_file.
fn read_working_set(dir string) (u64, bool) {
	current, current_ok := read_memory_current(dir)
	if current_ok {
		stat_content := os.read_file(dir + '/memory.stat') or { return working_set(current, 0), true }
		inactive := parse_stat_value(stat_content, 'inactive_file')
		return working_set(current, inactive), true
	}
	return read_memory_stat_working_set(dir)
}

// read_memory_current parses the memory.current gauge when it is exposed.
fn read_memory_current(dir string) (u64, bool) {
	content := os.read_file(dir + '/memory.current') or { return u64(0), false }
	text := content.trim_space()
	value := text.u64()
	if text != value.str() {
		return u64(0), false
	}
	return value, true
}

// read_memory_stat_working_set estimates memory from memory.stat fields.
// It sums the top-level anon, file, kernel, sock, and vmalloc charges, then subtracts inactive_file.
// Subset fields such as slab, pagetables, and shmem are already counted inside those totals.
fn read_memory_stat_working_set(dir string) (u64, bool) {
	content := os.read_file(dir + '/memory.stat') or { return u64(0), false }
	mut total := u64(0)
	for key in ['anon', 'file', 'kernel', 'sock', 'vmalloc'] {
		total += parse_stat_value(content, key)
	}
	if total == 0 {
		return u64(0), false
	}
	return working_set(total, parse_stat_value(content, 'inactive_file')), true
}

fn read_cpu_usage_usec(dir string) (u64, bool) {
	content := os.read_file(dir + '/cpu.stat') or { return u64(0), false }
	return parse_cpu_usage_usec(content)
}

// parse_cpu_usage_usec returns usage_usec from cpu.stat content.
fn parse_cpu_usage_usec(content string) (u64, bool) {
	for line in content.split_into_lines() {
		fields := line.split(' ').filter(it != '')
		if fields.len == 2 && fields[0] == 'usage_usec' {
			return fields[1].u64(), true
		}
	}
	return u64(0), false
}

// parse_cgroup_path returns the cgroup v2 path from /proc/<pid>/cgroup content.
fn parse_cgroup_path(content string) string {
	for line in content.split_into_lines() {
		if line.starts_with('0::') {
			return line[3..].trim_space()
		}
	}
	return ''
}

// parse_stat_value returns the value for a key in a cgroup stat file.
fn parse_stat_value(content string, key string) u64 {
	for line in content.split_into_lines() {
		fields := line.split(' ').filter(it != '')
		if fields.len == 2 && fields[0] == key {
			return fields[1].u64()
		}
	}
	return u64(0)
}

// working_set subtracts reclaimable inactive file memory, saturating at zero.
fn working_set(current u64, inactive_file u64) u64 {
	if inactive_file >= current {
		return u64(0)
	}
	return current - inactive_file
}

// cpu_percent_between converts a usage_usec delta to core-normalized percent.
fn cpu_percent_between(first u64, second u64, elapsed_us f64) f64 {
	if second <= first || elapsed_us <= 0 {
		return 0.0
	}
	return f64(second - first) / elapsed_us * 100.0
}

fn ms_since(started_nano i64) i64 {
	return (time.now().unix_nano() - started_nano) / 1000000
}
