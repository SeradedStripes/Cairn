module web

import os
import runtime
import updater
import time

struct ServerInfo {
	name           string
	version        string
	uptime         string
	cpu_percent    string
	memory_used    string
	memory_total   string
	memory_percent string
}

fn (s Server) server_info() ServerInfo {
	now := time.now()
	uptime_seconds := int(now.unix() - s.started_at.unix())
	cpu_ticks := process_cpu_ticks() or { s.start_cpu_ticks }
	cpu_percent := if uptime_seconds > 0 && s.start_cpu_ticks > 0 && cpu_ticks >= s.start_cpu_ticks {
		f64(cpu_ticks - s.start_cpu_ticks) / f64(uptime_seconds)
	} else {
		0.0
	}
	memory_used := runtime.used_memory() or { u64(0) }
	memory_total := u64(runtime.total_memory() or { 0 })
	memory_percent := if memory_total > 0 {
		f64(memory_used) * 100.0 / f64(memory_total)
	} else {
		0.0
	}
	return ServerInfo{
		name:           os.hostname() or { 'Cairn server' }
		version:        updater.cairn_version
		uptime:         format_uptime(uptime_seconds)
		cpu_percent:    '${cpu_percent:.1f}%'
		memory_used:    format_mib(memory_used)
		memory_total:   format_mib(memory_total)
		memory_percent: '${memory_percent:.1f}%'
	}
}

fn process_cpu_ticks() !u64 {
	stat := os.read_file('/proc/self/stat')!
	fields := stat.all_after_last(') ').split(' ').filter(it != '')
	if fields.len <= 12 {
		return error('unexpected /proc/self/stat format')
	}
	return fields[11].u64() + fields[12].u64()
}

fn format_uptime(seconds int) string {
	mut remaining := seconds
	days := remaining / 86400
	remaining %= 86400
	hours := remaining / 3600
	remaining %= 3600
	minutes := remaining / 60
	remaining %= 60
	if days > 0 {
		return '${days}d ${hours}h ${minutes}m'
	}
	if hours > 0 {
		return '${hours}h ${minutes}m'
	}
	if minutes > 0 {
		return '${minutes}m ${remaining}s'
	}
	return '${remaining}s'
}

fn format_mib(bytes u64) string {
	return '${f64(bytes) / 1048576.0:.1f} MiB'
}
