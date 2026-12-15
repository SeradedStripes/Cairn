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
// Available is false when the host cgroup root cannot be read.
pub struct CgroupUsage {
pub:
	cpu_percent     f64
	mem_working_set u64
	containers      []ContainerUsage
	available       bool
}

struct PidRef {
	name string
	pid  int
}

// cgroup_usage samples the host cgroup root and each running container.
// Cairn runs with pid host access, so /proc/1/root exposes the host tree.
pub fn (c Client) cgroup_usage() !CgroupUsage {
	containers := c.containers()!
	mut names := []string{cap: containers.len}
	for container in containers {
		names << container.name.trim_left('/')
	}
	pid_by_name := c.container_pids(names)
	mut refs := []PidRef{cap: containers.len}
	for name in names {
		mut pid := pid_by_name[name] or { 0 }
		if pid <= 0 {
			pid = c.container_pid(name) or { continue }
		}
		if pid <= 0 {
			continue
		}
		refs << PidRef{ name: name, pid: pid }
	}
	return sample_cgroup_usage(host_cgroup_root(), refs)
}

fn host_cgroup_root() string {
	override := os.getenv('CAIRN_HOST_CGROUP_ROOT')
	if override != '' {
		return override.trim_right('/')
	}
	return '/proc/1/root/sys/fs/cgroup'
}

// sample_cgroup_usage reads working-set memory and CPU deltas under root.
fn sample_cgroup_usage(root string, refs []PidRef) CgroupUsage {
	_, root_ok := read_working_set(root)
	if !root_ok {
		return CgroupUsage{}
	}
	mut first_by_name := map[string]u64{}
	mut first_ok_by_name := map[string]bool{}
	for container_ref in refs {
		dir, ok := container_cgroup_dir(root, container_ref.pid)
		if ok {
			usage, read_ok := read_cpu_usage_usec(dir)
			first_by_name[container_ref.name] = usage
			first_ok_by_name[container_ref.name] = read_ok
		}
	}
	root_first, root_first_ok := read_cpu_usage_usec(root)
	started := time.now().unix_nano()
	time.sleep(100 * time.millisecond)
	elapsed_us := f64(time.now().unix_nano() - started) / 1000.0
	root_second, root_second_ok := read_cpu_usage_usec(root)
	mut containers := []ContainerUsage{cap: refs.len}
	for container_ref in refs {
		dir, dir_ok := container_cgroup_dir(root, container_ref.pid)
		if !dir_ok {
			continue
		}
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
	if refs.len > 0 && containers.len == 0 {
		return CgroupUsage{}
	}
	mut host_cpu := 0.0
	if root_first_ok && root_second_ok {
		host_cpu = cpu_percent_between(root_first, root_second, elapsed_us)
	}
	root_mem, _ := read_working_set(root)
	return CgroupUsage{
		cpu_percent:     host_cpu
		mem_working_set: root_mem
		containers:      containers
		available:       true
	}
}

fn container_cgroup_dir(root string, pid int) (string, bool) {
	content := os.read_file('/proc/${pid}/cgroup') or { return '', false }
	path := parse_cgroup_path(content)
	if path == '' {
		return '', false
	}
	return root + path, true
}

// read_working_set returns memory.current minus inactive_file.
fn read_working_set(dir string) (u64, bool) {
	current_content := os.read_file(dir + '/memory.current') or { return u64(0), false }
	current_text := current_content.trim_space()
	current := current_text.u64()
	if current_text != current.str() {
		return u64(0), false
	}
	stat_content := os.read_file(dir + '/memory.stat') or { return u64(working_set(current, 0)), true }
	inactive := parse_stat_value(stat_content, 'inactive_file')
	return working_set(current, inactive), true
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
