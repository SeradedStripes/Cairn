module containerd

import os
import time

// ContainerUsage is one container's cgroup usage.
// CPU is core-normalized percent, so 100% means one whole core.
pub struct ContainerUsage {
pub:
	name            string
	cpu_percent     f64
	mem_working_set u64
}

// CgroupUsage is host-root cgroup usage plus every readable container.
// Available means at least the container readings are usable.
// MemAvailable and CpuAvailable report the host-root signals separately.
pub struct CgroupUsage {
pub:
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
pub:
	name            string
	cpu_usage_usec  u64
	cpu_known       bool
	mem_working_set u64
	mem_known       bool
}

// ResourceCounters is raw host-root and per-container counters, read once.
pub struct ResourceCounters {
pub:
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
	usage := sample_cgroup_usage(host_cgroup_root(), refs)
	sample_ms := ms_since(started) - ps_ms - scan_ms - inspect_ms
	total_ms := ms_since(started)
	if total_ms > 400 {
		eprintln('cairn containerd: cgroup_usage slow total=${total_ms}ms ps=${ps_ms}ms scan=${scan_ms}ms inspect=${inspect_ms}ms sample=${sample_ms}ms containers=${containers.len} located=${refs.len} available=${usage.available}')
	}
	return usage
}

// locate_container_refs maps containers to cgroup paths via /proc scan.
// Containers the scan misses fall back to batched and per-container inspect.
fn (c Client) locate_container_refs(containers []Container) ([]PidRef, i64, i64) {
	scan_started := time.now().unix_nano()
	path_by_name := scan_container_cgroup_paths(containers)
	mut scan_ms := ms_since(scan_started)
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
		// Per-container inspect only when the batch yielded nothing at all.
		// Partial batch results are used as-is; misses retry next sample.
		if pid_by_name.len == 0 {
			for name in missing {
				pid := c.container_pid(name) or { 0 }
				if pid > 0 {
					pid_by_name[name] = pid
				}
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
	return refs, scan_ms, inspect_ms
}

// resource_counters reads raw cpu.stat and memory counters once, without sampling.
pub fn (c Client) resource_counters() !ResourceCounters {
	containers := c.containers()!
	refs, _, _ := c.locate_container_refs(containers)
	return read_resource_counters(host_cgroup_root(), refs)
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

fn host_cgroup_root() string {
	override := os.getenv('CAIRN_HOST_CGROUP_ROOT')
	if override != '' {
		return override.trim_right('/')
	}
	return '/proc/1/root/sys/fs/cgroup'
}

// scan_container_cgroup_paths maps container names to cgroup paths via /proc.
// Container cgroup paths embed the container ID, so no inspect calls are needed.
fn scan_container_cgroup_paths(containers []Container) map[string]string {
	mut found := map[string]string{}
	if containers.len == 0 {
		return found
	}
	entries := os.ls('/proc') or { return found }
	// Ascending PID order finds long-running containers sooner on busy hosts.
	mut pids := []int{cap: entries.len}
	for entry in entries {
		pid := entry.int()
		if pid > 0 && entry == pid.str() {
			pids << pid
		}
	}
	pids.sort()
	for pid in pids {
		if found.len == containers.len {
			break
		}
		content := os.read_file('/proc/${pid}/cgroup') or { continue }
		path := parse_cgroup_path(content)
		if path == '' {
			continue
		}
		for container in containers {
			name := container.name.trim_left('/')
			if name in found {
				continue
			}
			if cgroup_path_matches(path, container.id) {
				found[name] = path
			}
		}
	}
	return found
}

// cgroup_path_matches reports whether a path segment embeds the container ID.
fn cgroup_path_matches(path string, container_id string) bool {
	if container_id == '' {
		return false
	}
	for segment in path.split('/') {
		if segment.contains(container_id) {
			return true
		}
	}
	return false
}

fn cgroup_path_for_pid(pid int) (string, bool) {
	content := os.read_file('/proc/${pid}/cgroup') or { return '', false }
	path := parse_cgroup_path(content)
	if path == '' {
		return '', false
	}
	return path, true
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
// It sums anon, file, kernel, and other resident categories, then subtracts inactive_file.
fn read_memory_stat_working_set(dir string) (u64, bool) {
	content := os.read_file(dir + '/memory.stat') or { return u64(0), false }
	mut total := u64(0)
	for key in ['anon', 'file', 'kernel', 'sock', 'vmalloc', 'shmem', 'slab_reclaimable',
		'slab_unreclaimable', 'pagetables', 'percpu', 'unevictable'] {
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
