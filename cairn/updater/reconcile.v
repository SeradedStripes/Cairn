module updater

import containerd
import db

// reconcile_desired_state queues deploys for services that should be running but are not.
// It runs once at startup so services recover after an unclean host reboot.
pub fn reconcile_desired_state(store &db.Client, runtime containerd.Client) ! {
	mut store_copy := *store
	stale := store_copy.fail_stale_running_deployments() or {
		eprintln('cairn reconcile: could not clear stale deployments: ${err}')
		0
	}
	if stale > 0 {
		eprintln('cairn reconcile: marked ${stale} interrupted deployment(s) as failed')
	}
	services := store_copy.all_services()!
	if services.len == 0 {
		return
	}
	containers := runtime.containers()!
	active := store_copy.active_deployment_service_uids()!
	mut queued := 0
	for service in services {
		if service.desired_state != 'running' {
			continue
		}
		if service.image.trim_space() == '' {
			continue
		}
		if active[service.uid] {
			continue
		}
		if service_is_running(service, containers) {
			continue
		}
		store_copy.create_deployment(service.app_uid, service.uid, service.image, .deploy) or {
			eprintln('cairn reconcile: could not queue ${service.name} (${service.uid}): ${err}')
			continue
		}
		queued++
		eprintln('cairn reconcile: queued deploy for ${service.name} (${service.uid})')
	}
	if queued > 0 {
		eprintln('cairn reconcile: queued ${queued} service(s) for startup recovery')
	}
}

fn service_is_running(service db.Service, containers []containerd.Container) bool {
	for container in containers {
		name := container.name.trim_left('/')
		if name.starts_with('cairn-${service.uid}-') {
			return true
		}
		prefix := 'cairn-${service.app_uid}-${service.name}-'
		if name.starts_with(prefix) {
			suffix := name[prefix.len..]
			if suffix != '' && suffix.int().str() == suffix {
				return true
			}
		}
	}
	return false
}
