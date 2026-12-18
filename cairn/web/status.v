module web

import containerd
import db

fn no_containers() ![]containerd.Container {
	return error('no container lister configured')
}

fn no_stats() ![]containerd.ContainerStats {
	return error('no container stats lister configured')
}

fn no_cgroup() !containerd.CgroupUsage {
	return error('no cgroup usage sampler configured')
}

fn no_disk() !containerd.DiskUsage {
	return error('no disk usage sampler configured')
}

pub fn (mut s Server) set_container_stats_fn(stats_fn fn () ![]containerd.ContainerStats) {
	s.stats_fn = stats_fn
	s.stats_enabled = true
}

pub fn (mut s Server) set_cgroup_usage_fn(cgroup_fn fn () !containerd.CgroupUsage) {
	s.cgroup_fn = cgroup_fn
	s.cgroup_enabled = true
}

pub fn (mut s Server) set_disk_usage_fn(disk_fn fn () !containerd.DiskUsage) {
	s.disk_fn = disk_fn
	s.disk_enabled = true
}

pub fn (mut s Server) set_container_lister(containers_fn fn () ![]containerd.Container) {
	s.containers_fn = containers_fn
	s.containers_enabled = true
}

// current_states resolves each service's current state.
// Live containers win when a lister is configured.
// Deployment history is the fallback when it is not.
fn (s Server) current_states(services []db.Service, deployments []db.Deployment) map[string]string {
	mut states := map[string]string{}
	mut live := []containerd.Container{}
	mut use_live := false
	if s.containers_enabled {
		mut list_failed := false
		live = s.containers_fn() or {
			list_failed = true
			[]containerd.Container{}
		}
		use_live = !list_failed
	}
	for service in services {
		states[service.uid] = if use_live {
			actual_state(service, live)
		} else {
			derived_state(service.uid, deployments)
		}
	}
	return states
}

fn actual_state(service db.Service, containers []containerd.Container) string {
	for container in containers {
		name := container.name.trim_left('/')
		if name.starts_with('cairn-${service.uid}-') {
			return 'running'
		}
		prefix := 'cairn-${service.app_uid}-${service.name}-'
		if name.starts_with(prefix) {
			suffix := name[prefix.len..]
			if suffix != '' && suffix.int().str() == suffix {
				return 'running'
			}
		}
	}
	return 'stopped'
}

fn derived_state(service_uid string, deployments []db.Deployment) string {
	mut latest_success := db.Deployment{}
	mut success_key := ''
	mut latest_any := db.Deployment{}
	mut any_key := ''
	for deployment in deployments {
		if deployment.service_uid != service_uid {
			continue
		}
		finished := deployment.finished_at
		key := if finished != '' { finished } else { deployment.created_at }
		if key >= any_key {
			any_key = key
			latest_any = deployment
		}
		if deployment.status == .succeeded && key >= success_key {
			success_key = key
			latest_success = deployment
		}
	}
	if latest_any.service_uid != '' && latest_any.status in [.pending, .running] {
		if success_key == '' || latest_any.created_at >= success_key {
			return action_in_progress(latest_any.action)
		}
	}
	if latest_success.service_uid != '' {
		return if latest_success.action == .stop { 'stopped' } else { 'running' }
	}
	if latest_any.service_uid != '' {
		if latest_any.status == .failed {
			return 'failed'
		}
		return action_in_progress(latest_any.action)
	}
	return 'not deployed'
}

fn action_in_progress(action db.DeploymentAction) string {
	return match action {
		.deploy { 'deploying' }
		.stop { 'stopping' }
		.restart { 'restarting' }
		.update { 'updating' }
	}
}
