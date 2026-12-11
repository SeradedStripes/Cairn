module updater

import db

struct TestAppStore {
mut:
	deployments []db.Deployment
	services    map[string]db.Service
}

struct TestAppRuntime {
	fail bool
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

fn (r TestAppRuntime) deploy(service db.Service, deployment db.Deployment) ! {
	if r.fail {
		return error('runtime failed')
	}
	if service.uid != deployment.service_uid {
		return error('service mismatch')
	}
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
	}
	mut app_updater := new_app(mut store, TestAppRuntime{}, 1)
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
	}
	mut app_updater := new_app(mut store, TestAppRuntime{
		fail: true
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
	}
	mut app_updater := new_app(mut store, TestAppRuntime{}, 1)
	assert app_updater.run_once()! == 0
}
