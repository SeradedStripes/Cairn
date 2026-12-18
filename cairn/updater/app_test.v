module updater

import db

struct TestAppStore {
mut:
	deployments []db.Deployment
	services    map[string]db.Service
	apps        map[string]db.App
	settings    map[string]string
}

struct TestAppRuntime {
	fail             bool
	expected_compose string
}

struct TestComposeTransformer {
	suffix string
}

fn (s TestAppStore) app_by_uid(uid string) !db.App {
	return s.apps[uid] or { error('app not found: ${uid}') }
}

fn (s TestAppStore) get_setting(key string) !string {
	return s.settings[key] or { '' }
}

fn (s TestAppStore) pending_deployments(limit int) ![]db.Deployment {
	mut pending := []db.Deployment{}
	for deployment in s.deployments {
		if deployment.status == .pending {
			pending << deployment
		}
		if pending.len == limit {
			break
		}
	}
	return pending
}

fn (s TestAppStore) service_by_uid(uid string) !db.Service {
	return s.services[uid] or { error('service not found: ${uid}') }
}

fn (mut s TestAppStore) start_deployment(uid string) !bool {
	for i, deployment in s.deployments {
		if deployment.uid == uid && deployment.status == .pending {
			s.deployments[i] = db.Deployment{
				...deployment
				status: .running
			}
			return true
		}
	}
	return false
}

fn (mut s TestAppStore) finish_deployment(uid string, status db.DeploymentStatus, message string) ! {
	for i, deployment in s.deployments {
		if deployment.uid == uid {
			s.deployments[i] = db.Deployment{
				...deployment
				status: status
				error:  message
			}
			return
		}
	}
	return error('deployment not found: ${uid}')
}

fn (r TestAppRuntime) deploy(compose string, service db.Service, deployment db.Deployment) ! {
	if r.fail {
		return error('runtime failed')
	}
	if deployment.action != .deploy {
		return error('deploy received action ${deployment.action}')
	}
	if compose != r.expected_compose {
		return error('unexpected transformed Compose source')
	}
	if service.uid != deployment.service_uid {
		return error('service mismatch')
	}
}

fn (r TestAppRuntime) stop(compose string, service db.Service, deployment db.Deployment) ! {
	if r.fail {
		return error('runtime failed')
	}
	if deployment.action != .stop {
		return error('stop received action ${deployment.action}')
	}
	if compose != r.expected_compose {
		return error('unexpected Compose source for stop')
	}
	if service.uid != deployment.service_uid {
		return error('service mismatch')
	}
}

fn (r TestAppRuntime) restart(compose string, service db.Service, deployment db.Deployment) ! {
	if r.fail {
		return error('runtime failed')
	}
	if deployment.action != .restart {
		return error('restart received action ${deployment.action}')
	}
	if compose != r.expected_compose {
		return error('unexpected transformed Compose source')
	}
	if service.uid != deployment.service_uid {
		return error('service mismatch')
	}
}

fn (r TestAppRuntime) update(compose string, service db.Service, deployment db.Deployment) ! {
	if r.fail {
		return error('runtime failed')
	}
	if deployment.action != .update {
		return error('update received action ${deployment.action}')
	}
	if compose != r.expected_compose {
		return error('unexpected transformed Compose source')
	}
	if service.uid != deployment.service_uid {
		return error('service mismatch')
	}
}

fn (t TestComposeTransformer) transform(compose string, _app db.App, _service db.Service, _deployment db.Deployment) !string {
	return compose + t.suffix
}

fn test_app_updater_completes_pending_deployment() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep1'
				app_uid:     'app1'
				service_uid: 'svc1'
				image:       'nginx'
				status:      .pending
			},
		]
		services:    {
			'svc1': db.Service{
				uid:     'svc1'
				app_uid: 'app1'
				image:   'nginx'
			}
		}
		apps:        {
			'app1': db.App{
				uid:     'app1'
				compose: 'services: {}'
			}
		}
	}
	mut app_updater := new_app(mut store, TestAppRuntime{
		expected_compose: 'services: {}'
	}, 1)
	assert app_updater.run_once()! == 1
	assert store.deployments[0].status == .succeeded
	assert store.deployments[0].error == ''
}

fn test_app_updater_records_runtime_failure() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep1'
				app_uid:     'app1'
				service_uid: 'svc1'
				image:       'nginx'
				status:      .pending
			},
		]
		services:    {
			'svc1': db.Service{
				uid:     'svc1'
				app_uid: 'app1'
			}
		}
		apps:        {
			'app1': db.App{
				uid:     'app1'
				compose: 'services: {}'
			}
		}
	}
	mut app_updater := new_app(mut store, TestAppRuntime{
		fail:             true
		expected_compose: 'services: {}'
	}, 1)
	assert app_updater.run_once()! == 1
	assert store.deployments[0].status == .failed
	assert store.deployments[0].error == 'runtime failed'
}

fn test_app_updater_fails_when_service_is_missing() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep1'
				app_uid:     'app1'
				service_uid: 'missing'
				status:      .pending
			},
		]
		services:    map[string]db.Service{}
		apps:        map[string]db.App{}
	}
	mut app_updater := new_app(mut store, TestAppRuntime{}, 1)
	assert app_updater.run_once()! == 1
	assert store.deployments[0].status == .failed
	assert store.deployments[0].error.contains('service not found')
}

fn test_app_updater_does_not_claim_completed_deployment() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep1'
				app_uid:     'app1'
				service_uid: 'svc1'
				status:      .succeeded
			},
		]
		services:    map[string]db.Service{}
		apps:        map[string]db.App{}
	}
	mut app_updater := new_app(mut store, TestAppRuntime{}, 1)
	assert app_updater.run_once()! == 0
}

fn test_app_updater_transforms_compose_before_runtime() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep1'
				app_uid:     'app1'
				service_uid: 'svc1'
				image:       'nginx'
				status:      .pending
			},
		]
		services:    {
			'svc1': db.Service{
				uid:     'svc1'
				app_uid: 'app1'
				name:    'web'
			}
		}
		apps:        {
			'app1': db.App{
				uid:     'app1'
				compose: 'services: {}'
			}
		}
	}
	mut app_updater := new_app_with_transformer(mut store, TestAppRuntime{
		expected_compose: 'services: {}\nlabels: traefik'
	}, TestComposeTransformer{
		suffix: '\nlabels: traefik'
	}, 1)
	assert app_updater.run_once()! == 1
	assert store.deployments[0].status == .succeeded
}

fn test_app_updater_dispatches_stop_without_transform() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep-stop'
				app_uid:     'app1'
				service_uid: 'svc1'
				status:      .pending
				action:      .stop
			},
		]
		services:    {
			'svc1': db.Service{
				uid:     'svc1'
				app_uid: 'app1'
				name:    'web'
				image:   'nginx'
			}
		}
		apps:        {
			'app1': db.App{
				uid:     'app1'
				compose: 'services: {}'
			}
		}
	}
	mut app_updater := new_app_with_transformer(mut store, TestAppRuntime{
		expected_compose: 'services: {}'
	}, TestComposeTransformer{
		suffix: '\nlabels: traefik'
	}, 1)
	assert app_updater.run_once()! == 1
	assert store.deployments[0].status == .succeeded
}

fn test_app_updater_dispatches_restart_with_transform() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep-restart'
				app_uid:     'app1'
				service_uid: 'svc1'
				image:       'nginx'
				status:      .pending
				action:      .restart
			},
		]
		services:    {
			'svc1': db.Service{
				uid:     'svc1'
				app_uid: 'app1'
				name:    'web'
				image:   'nginx'
			}
		}
		apps:        {
			'app1': db.App{
				uid:     'app1'
				compose: 'services: {}'
			}
		}
	}
	mut app_updater := new_app_with_transformer(mut store, TestAppRuntime{
		expected_compose: 'services: {}\nlabels: traefik'
	}, TestComposeTransformer{
		suffix: '\nlabels: traefik'
	}, 1)
	assert app_updater.run_once()! == 1
	assert store.deployments[0].status == .succeeded
}

fn test_app_updater_dispatches_update_with_transform() {
	mut store := TestAppStore{
		deployments: [
			db.Deployment{
				uid:         'dep-update'
				app_uid:     'app1'
				service_uid: 'svc1'
				image:       'nginx:latest'
				status:      .pending
				action:      .update
			},
		]
		services:    {
			'svc1': db.Service{
				uid:     'svc1'
				app_uid: 'app1'
				name:    'web'
				image:   'nginx:latest'
			}
		}
		apps:        {
			'app1': db.App{
				uid:     'app1'
				compose: 'services: {}'
			}
		}
	}
	mut app_updater := new_app_with_transformer(mut store, TestAppRuntime{
		expected_compose: 'services: {}\nlabels: traefik'
	}, TestComposeTransformer{
		suffix: '\nlabels: traefik'
	}, 1)
	assert app_updater.run_once()! == 1
	assert store.deployments[0].status == .succeeded
}
