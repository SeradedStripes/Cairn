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
	errors         []string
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
	merged_dir string
	upper_dir  string
	mounts     []MountInspect
}

// disk_usage measures rootfs, writable-layer, and mount sizes per container.
// Running containers are measured through /proc.
// Nerdctl dockercompat inspect does not fill GraphDriver, so /proc is the reliable source for running containers.
// Stopped containers have no PID.
// Stopped containers are measured through GraphDriver when present, else by temporarily mounting their rootfs with nerdctl mount, else by image size.
pub fn (c Client) disk_usage() !DiskUsage {
	started := time.now().unix_nano()
	containers := c.containers_all()!
	mut names := []string{cap: containers.len}
	for container in containers {
		names << container.name.trim_left('/')
	}
	pid_by_name := c.container_pids(names)
	inspect_started := time.now().unix_nano()
	inspects := c.inspect_all(names)
	inspect_ms := ms_since(inspect_started)
	images_started := time.now().unix_nano()
	images := c.image_sizes()
	images_ms := ms_since(images_started)
	du_started := time.now().unix_nano()
	mut result := []ContainerDiskUsage{cap: containers.len}
	mut mounted_names := []string{}
	mut mounted_idx := []int{}
	for container in containers {
		name := container.name.trim_left('/')
		insp := match_inspect(inspects, name, container.id)
		mut usage := ContainerDiskUsage{
			name:   name
			id:     container.id
			image:  insp.image
			mounts: []MountUsage{}
		}
		pid := pid_by_name[name] or { 0 }
		if pid > 0 {
			// The trailing slash makes du follow the /proc symlink.
			root_path := '/proc/${pid}/root/'
			size, ok := du_bytes(root_path)
			usage.rootfs_bytes = size
			if !ok {
				usage.errors << 'rootfs could not be measured at ${root_path}'
			}
			upperdir := overlay_upperdir(pid)
			if upperdir != '' {
				writable, writable_ok := du_bytes(upperdir)
				usage.writable_bytes = writable
				usage.writable_known = writable_ok
				if !writable_ok {
					usage.errors << 'writable layer could not be measured at ${upperdir}'
				}
			}
		} else {
			mut measured := false
			if insp.merged_dir != '' {
				size, ok := du_bytes(insp.merged_dir)
				if ok {
					usage.rootfs_bytes = size
					measured = true
				}
			}
			if insp.upper_dir != '' {
				writable, ok := du_bytes(insp.upper_dir)
				if ok {
					usage.writable_bytes = writable
					usage.writable_known = true
				}
			}
			if !measured || !usage.writable_known {
				mountpoint, mount_ok := c.mount_container(name)
				if mount_ok {
					mounted_names << name
					mounted_idx << result.len
					if !measured {
						size, du_ok := du_bytes(mountpoint)
						if du_ok {
							usage.rootfs_bytes = size
							measured = true
						}
					}
					if !usage.writable_known {
						upperdir := mount_overlay_upperdir(mountpoint)
						if upperdir != '' {
							writable, du_ok := du_bytes(upperdir)
							if du_ok {
								usage.writable_bytes = writable
								usage.writable_known = true
							}
						}
					}
				}
			}
			if !measured {
				image_name := if insp.image != '' { insp.image } else { container.image }
				size, found := image_size_for(images, image_name)
				if found {
					usage.rootfs_bytes = size
					measured = true
					usage.errors << 'container is not running; rootfs estimated from image size'
				}
				if !found {
					usage.errors << 'container is not running and its rootfs could not be measured'
				}
			}
		}
		for mount in insp.mounts {
			mut mount_usage := MountUsage{
				source:      mount.source
				destination: mount.destination
				typ:         mount.typ
			}
			if mount.typ != 'tmpfs' && mount.source != '' {
				size, ok := du_bytes(mount.source)
				mount_usage.size_bytes = size
				if !ok {
					usage.errors << 'mount ${mount.destination} could not be measured at ${mount.source}'
				}
			}
			usage.mounts << mount_usage
		}
		result << usage
	}
	for i, mounted_name in mounted_names {
		if !c.umount_container(mounted_name) {
			result[mounted_idx[i]].errors << 'temporary rootfs mount for ${mounted_name} could not be removed'
		}
	}
	du_ms := ms_since(du_started)
	total_ms := ms_since(started)
	if total_ms > 800 {
		eprintln('cairn containerd: disk_usage slow total=${total_ms}ms inspect=${inspect_ms}ms du=${du_ms}ms images=${images_ms}ms containers=${containers.len}')
	}
	return DiskUsage{
		containers: result
		images:     images
		available:  true
	}
}

// mount_container temporarily mounts a stopped container's rootfs and returns its path.
fn (c Client) mount_container(name string) (string, bool) {
	result := shell.run(.nerdctl_mount, [c.nerdctl_bin, c.socket, name]) or { return '', false }
	if result.exit_code != 0 {
		return '', false
	}
	mut lines := []string{}
	for line in result.stdout.split_into_lines() {
		if line.trim_space() != '' {
			lines << line.trim_space()
		}
	}
	if lines.len == 0 {
		return '', false
	}
	return lines[lines.len - 1], true
}

fn (c Client) umount_container(name string) bool {
	result := shell.run(.nerdctl_umount, [c.nerdctl_bin, c.socket, name]) or { return false }
	return result.exit_code == 0
}

// mount_overlay_upperdir finds the upperdir of an overlay mount in our own mountinfo.
fn mount_overlay_upperdir(mountpoint string) string {
	content := os.read_file('/proc/self/mountinfo') or { return '' }
	return parse_overlay_upperdir_at(content, mountpoint)
}

// image_size_for finds a local image's size by exact or suffix name match.
fn image_size_for(images []ImageUsage, name string) (u64, bool) {
	if name == '' {
		return u64(0), false
	}
	for image in images {
		if image.name == name {
			return image.size_bytes, true
		}
	}
	for image in images {
		if image.name.ends_with('/${name}') || name.ends_with('/${image.name}') {
			return image.size_bytes, true
		}
	}
	return u64(0), false
}

// overlay_upperdir reads a container's overlay upper layer from mountinfo.
fn overlay_upperdir(pid int) string {
	content := os.read_file('/proc/${pid}/mountinfo') or { return '' }
	return parse_overlay_upperdir(content)
}

// parse_overlay_upperdir finds upperdir= on the overlay root mount.
fn parse_overlay_upperdir(content string) string {
	return parse_overlay_upperdir_at(content, '/')
}

// parse_overlay_upperdir_at finds upperdir= on the overlay mount at mountpoint.
fn parse_overlay_upperdir_at(content string, mountpoint string) string {
	for line in content.split_into_lines() {
		fields := line.split(' ').filter(it != '')
		if fields.len < 7 || fields[4] != mountpoint {
			continue
		}
		dash := fields.index('-')
		if dash < 0 || dash + 3 >= fields.len {
			continue
		}
		if fields[dash + 1] != 'overlay' {
			continue
		}
		for option in fields[dash + 3].split(',') {
			if option.starts_with('upperdir=') {
				return option.all_after('upperdir=')
			}
		}
	}
	return ''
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
		graph_driver := (obj['GraphDriver'] or { json2.null }).as_map()
		graph_data := (graph_driver['Data'] or { json2.null }).as_map()
		inspects << ContainerInspect{
			name:       any_str(obj, 'Name').trim_left('/')
			id:         any_str(obj, 'Id')
			image:      if image != '' { image } else { any_str(obj, 'Image') }
			merged_dir: any_str(graph_data, 'MergedDir')
			upper_dir:  any_str(graph_data, 'UpperDir')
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

// du_bytes measures a path with du -skx, staying on one filesystem.
fn du_bytes(path string) (u64, bool) {
	resolved := host_path(path)
	du := os.find_abs_path_of_executable('du') or { '/bin/du' }
	process := os.exec([du, '-skx', resolved])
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
