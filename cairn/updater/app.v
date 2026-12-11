module updater

import containerd
import db
import time

const app_batch_limit = 10
const default_poll_seconds = 5

pub interface AppStore {
	pending_deployments(limit int) ![]db.Deployment
	service_by_uid(uid string) !db.Service
mut:
	start_deployment(uid string) !bool
	finish_deployment(uid string, status db.DeploymentStatus, message string) !
}

pub interface AppRuntime {
	deploy(service db.Service, deployment db.Deployment) !
}

// AppUpdater claims pending deployments, executes them, and records their outcome.
pub struct AppUpdater {
pub:
	runtime      AppRuntime
	poll_seconds int = default_poll_seconds
mut:
	store AppStore
}

pub fn new_app(mut store AppStore, runtime AppRuntime, poll_seconds int) AppUpdater {
	return AppUpdater{
		store:        store
		runtime:      runtime
		poll_seconds: if poll_seconds > 0 { poll_seconds } else { default_poll_seconds }
	}
}

// run_once processes one batch of queued deployments.
pub fn (mut a AppUpdater) run_once() !int {
	pending := a.store.pending_deployments(app_batch_limit)!
	mut processed := 0
	for deployment in pending {
		if !a.store.start_deployment(deployment.uid)! {
			continue
		}
		processed++
		service := a.store.service_by_uid(deployment.service_uid) or {
			a.store.finish_deployment(deployment.uid, .failed, err.str())!
			continue
		}
		if service.app_uid != deployment.app_uid {
			a.store.finish_deployment(deployment.uid, .failed, 'deployment service belongs to another app')!
			continue
		}
		a.runtime.deploy(service, deployment) or {
			a.store.finish_deployment(deployment.uid, .failed, err.str())!
			continue
		}
		a.store.finish_deployment(deployment.uid, .succeeded, '')!
	}
	return processed
}

// run_app polls for queued deployments and logs transient failures.
pub fn run_app(store &db.Client, runtime containerd.Client, poll_seconds int) {
	mut store_copy := *store
	mut app_updater := new_app(mut store_copy, runtime, poll_seconds)
	for {
		app_updater.run_once() or { eprintln('cairn app updater: ${err}') }
		time.sleep(time.second * app_updater.poll_seconds)
	}
}
