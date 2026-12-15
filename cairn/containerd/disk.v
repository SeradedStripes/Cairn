module containerd

import os
import shell
import time
import x.json2

// MountUsage is the measured size of one container mount.
pub struct MountUsage {
pub mut:
	source      string
	destination string
	typ         string
	size_bytes  u64
}

// ContainerDiskUsage is one container's measured filesystem usage.
pub struct ContainerDiskUsage {
pub mut:
	name           string
	id             string
	image          string
	rootfs_bytes   u64
	writable_bytes u64
	writable_known bool
	mounts         []MountUsage
}

// ImageUsage is one local image's reported size.
pub struct ImageUsage {
pub:
	id         string
	name       string
	size_bytes u64
}

// DiskUsage is every container's disk usage plus local image sizes.
pub struct DiskUsage {
pub:
	containers []ContainerDiskUsage
	images     []ImageUsage
	available  bool
}

struct MountInspect {
	source      string
	destination string
	typ         string
}

struct ContainerInspect {
	name       string
	id         string
	image      string
	upper_dir  string
	merged_dir string
	mounts     []MountInspect
}

// disk_usage measures rootfs, writable-layer, and mount sizes per container.
pub fn (c Client) disk_usage() !DiskUsage {
	started := time.now().unix_nano()
	containers := c.containers()!
	mut names := []string{cap: containers.len}
	for container in containers {
		names << container.name.trim_left('/')
	}
	inspect_started := time.now().unix_nano()
	inspects := c.inspect_all(names)
	inspect_ms := ms_since(inspect_started)
	du_started := time.now().unix_nano()
	mut result := []ContainerDiskUsage{cap: containers.len}
	for container in containers {
		name := container.name.trim_left('/')
		insp := match_inspect(inspects, name, container.id)
		mut usage := ContainerDiskUsage{
			name:   name
			id:     container.id
			image:  insp.image
			mounts: []MountUsage{}
		}
		if insp.merged_dir != '' {
			usage.rootfs_bytes, _ = du_bytes(insp.merged_dir)
		}
		if insp.upper_dir != '' {
			dir := writable_dir(insp.upper_dir)
			if dir != '' {
				size, ok := du_bytes(dir)
				usage.writable_bytes = size
				usage.writable_known = ok
			}
		}
		for mount in insp.mounts {
			mut mount_usage := MountUsage{
				source:      mount.source
				destination: mount.destination
				typ:         mount.typ
			}
			if mount.typ != 'tmpfs' && mount.source != '' {
				mount_usage.size_bytes, _ = du_bytes(mount.source)
			}
			usage.mounts << mount_usage
		}
		result << usage
	}
	du_ms := ms_since(du_started)
	images_started := time.now().unix_nano()
	images := c.image_sizes()
	images_ms := ms_since(images_started)
	total_ms := ms_since(started)
	if total_ms > 800 {
		eprintln('cairn containerd: disk_usage slow total=${total_ms}ms inspect=${inspect_ms}ms du=${du_ms}ms images=${images_ms}ms containers=${containers.len} matched=${inspects.len}')
	}
	return DiskUsage{
		containers: result
		images:     images
		available:  true
	}
}

fn (c Client) inspect_all(names []string) []ContainerInspect {
	if names.len == 0 {
		return []
	}
	mut args := [c.nerdctl_bin, c.socket]
	args << names
	result := shell.run(.nerdctl_inspect_all, args) or { return []ContainerInspect{} }
	if result.exit_code == 0 {
		parsed := parse_container_inspect(result.stdout)
		if parsed.len > 0 {
			return parsed
		}
	}
	mut fallback := []ContainerInspect{}
	for name in names {
		single := shell.run(.nerdctl_inspect, [c.nerdctl_bin, c.socket, name]) or { continue }
		if single.exit_code != 0 {
			continue
		}
		fallback << parse_container_inspect(single.stdout)
	}
	return fallback
}

fn (c Client) image_sizes() []ImageUsage {
	result := shell.run(.nerdctl_images, [c.nerdctl_bin, c.socket]) or { return []ImageUsage{} }
	if result.exit_code != 0 {
		return []ImageUsage{}
	}
	return parse_image_sizes(result.stdout)
}

fn match_inspect(inspects []ContainerInspect, name string, id string) ContainerInspect {
	for insp in inspects {
		if insp.name == name {
			return insp
		}
	}
	for insp in inspects {
		if id != '' && insp.id != '' && (insp.id.starts_with(id) || id.starts_with(insp.id)) {
			return insp
		}
	}
	return ContainerInspect{}
}

// parse_container_inspect reads dockercompat inspect JSON for many containers.
fn parse_container_inspect(output string) []ContainerInspect {
	document := json2.decode[json2.Any](output, json2.DecoderOptions{}) or {
		return []ContainerInspect{}
	}
	mut items := []json2.Any{}
	if document is []json2.Any {
		for item in document {
			items << item
		}
	} else {
		items = [document]
	}
	mut inspects := []ContainerInspect{cap: items.len}
	for item in items {
		obj := item.as_map()
		graph := (obj['GraphDriver'] or { json2.null }).as_map()
		data := (graph['Data'] or { json2.null }).as_map()
		config := (obj['Config'] or { json2.null }).as_map()
		mut mounts := []MountInspect{}
		mounts_value := obj['Mounts'] or { json2.null }
		if mounts_value is []json2.Any {
			for mount_value in mounts_value {
				mount := mount_value.as_map()
				mounts << MountInspect{
					source:      any_str(mount, 'Source')
					destination: any_str(mount, 'Destination')
					typ:         any_str(mount, 'Type')
				}
			}
		}
		image := any_str(config, 'Image')
		inspects << ContainerInspect{
			name:       any_str(obj, 'Name').trim_left('/')
			id:         any_str(obj, 'Id')
			image:      if image != '' { image } else { any_str(obj, 'Image') }
			upper_dir:  any_str(data, 'UpperDir')
			merged_dir: any_str(data, 'MergedDir')
			mounts:     mounts
		}
	}
	return inspects
}

fn any_str(obj map[string]json2.Any, key string) string {
	return (obj[key] or { json2.Any('') }).str()
}

// parse_image_sizes reads id|repository|tag|size lines.
fn parse_image_sizes(output string) []ImageUsage {
	mut images := []ImageUsage{}
	for line in output.split_into_lines() {
		parts := line.trim_space().split('|')
		if parts.len != 4 {
			continue
		}
		id := parts[0].trim_space()
		repo := parts[1].trim_space()
		tag := parts[2].trim_space()
		mut name := id
		if repo != '' && repo != '<none>' {
			name = '${repo}:${tag}'
		}
		images << ImageUsage{
			id:         id
			name:       name
			size_bytes: parse_size_human(parts[3].trim_space())
		}
	}
	return images
}

// parse_size_human parses values such as 25.6 MB or 900 KiB.
fn parse_size_human(value string) u64 {
	units := ['TiB', 'TB', 'GiB', 'GB', 'MiB', 'MB', 'KiB', 'KB', 'B']
	multipliers := [u64(1099511627776), u64(1000000000000), u64(1073741824), u64(1000000000),
		u64(1048576), u64(1000000), u64(1024), u64(1000), u64(1)]
	for i, unit in units {
		if value.ends_with(unit) {
			number := value[..value.len - unit.len].trim_space().f64()
			return u64(number * f64(multipliers[i]))
		}
	}
	return 0
}

// parse_du_kb reads the kilobyte count from du -sk output.
fn parse_du_kb(output string) (u64, bool) {
	for line in output.split_into_lines() {
		mut fields := line.trim_space().split('\t')
		if fields.len == 0 {
			fields = line.trim_space().split(' ')
		}
		if fields.len == 0 {
			continue
		}
		text := fields[0].trim_space()
		kb := text.u64()
		if text == kb.str() {
			return kb * 1024, true
		}
	}
	return u64(0), false
}

// du_bytes measures a directory tree with du -sk.
fn du_bytes(path string) (u64, bool) {
	resolved := host_path(path)
	process := os.exec(['/bin/du', '-sk', resolved])
	return parse_du_kb(process.output)
}

// host_path prefers the direct path, then the same path on the host root.
fn host_path(path string) string {
	if os.exists(path) {
		return path
	}
	host := '/proc/1/root' + path
	if os.exists(host) {
		return host
	}
	return path
}

// writable_dir picks the upper layer contents directory when present.
fn writable_dir(upper_dir string) string {
	fs_dir := upper_dir + '/fs'
	if os.exists(host_path(fs_dir)) {
		return fs_dir
	}
	if os.exists(host_path(upper_dir)) {
		return upper_dir
	}
	return ''
}
