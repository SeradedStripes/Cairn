module updater

import containerd
import db
import time

const app_batch_limit = 10
const default_poll_seconds = 5

pub interface AppStore {
	pending_deployments(limit int) ![]db.Deployment
	app_by_uid(uid string) !db.App
	service_by_uid(uid string) !db.Service
	get_setting(key string) !string
mut:
	start_deployment(uid string) !bool
	finish_deployment(uid string, status db.DeploymentStatus, message string) !
}

pub interface AppRuntime {
	deploy(compose string, service db.Service, deployment db.Deployment) !
	stop(compose string, service db.Service, deployment db.Deployment) !
	restart(compose string, service db.Service, deployment db.Deployment) !
	update(compose string, service db.Service, deployment db.Deployment) !
}

pub interface ComposeTransformer {
	transform(compose string, app db.App, service db.Service, deployment db.Deployment) !string
}

pub struct IdentityComposeTransformer {}

fn (t IdentityComposeTransformer) transform(compose string, _app db.App, _service db.Service, _deployment db.Deployment) !string {
	return compose
}

// AppUpdater claims pending deployments, executes them, and records their outcome.
pub struct AppUpdater {
pub:
	runtime      AppRuntime
	transformer  ComposeTransformer
	poll_seconds int = default_poll_seconds
mut:
	store AppStore
}

pub fn new_app(mut store AppStore, runtime AppRuntime, poll_seconds int) AppUpdater {
	return new_app_with_transformer(mut store, runtime, IdentityComposeTransformer{},
		poll_seconds)
}

pub fn new_app_with_transformer(mut store AppStore, runtime AppRuntime, transformer ComposeTransformer, poll_seconds int) AppUpdater {
	return AppUpdater{
		store:        store
		runtime:      runtime
		transformer:  transformer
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
		app := a.store.app_by_uid(deployment.app_uid) or {
			a.store.finish_deployment(deployment.uid, .failed, err.str())!
			continue
		}
		email := a.store.get_setting('letsencrypt_email') or { '' }
		runtime_deployment := db.Deployment{
			...deployment
			env:          app.env
			acme_enabled: email.trim_space() != ''
		}
		mut source := app.compose
		if deployment.action != .stop {
			source = a.transformer.transform(app.compose, app, service, runtime_deployment) or {
				a.store.finish_deployment(deployment.uid, .failed, err.str())!
				continue
			}
		}
		mut failed := ''
		if deployment.action == .stop {
			a.runtime.stop(source, service, runtime_deployment) or { failed = err.str() }
		} else if deployment.action == .restart {
			a.runtime.restart(source, service, runtime_deployment) or { failed = err.str() }
		} else if deployment.action == .update {
			a.runtime.update(source, service, runtime_deployment) or { failed = err.str() }
		} else {
			a.runtime.deploy(source, service, runtime_deployment) or { failed = err.str() }
		}
		if failed != '' {
			a.store.finish_deployment(deployment.uid, .failed, failed)!
			continue
		}
		a.store.finish_deployment(deployment.uid, .succeeded, '')!
	}
	return processed
}

// run_app polls for queued deployments and logs transient failures.
pub fn run_app(store &db.Client, runtime containerd.Client, poll_seconds int) {
	run_app_with_transformer(store, runtime, IdentityComposeTransformer{}, poll_seconds)
}

// run_app_with_transformer runs the app worker with a Compose transformation stage.
pub fn run_app_with_transformer(store &db.Client, runtime containerd.Client, transformer ComposeTransformer, poll_seconds int) {
	mut store_copy := *store
	mut app_updater := new_app_with_transformer(mut store_copy, runtime, transformer,
		poll_seconds)
	for {
		app_updater.run_once() or { eprintln('cairn app updater: ${err}') }
		time.sleep(time.second * app_updater.poll_seconds)
	}
}
