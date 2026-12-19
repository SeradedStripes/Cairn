module updater

import containerd
import db

fn test_service_is_running_matches_rolling_and_compose_names() {
	service := db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
	}
	rolling := [containerd.Container{ name: 'cairn-svc1-dep1' }]
	compose := [containerd.Container{ name: 'cairn-app1-web-1' }]
	other := [containerd.Container{ name: 'cairn-svc2-dep1' }]
	assert service_is_running(service, rolling)
	assert service_is_running(service, compose)
	assert !service_is_running(service, other)
	assert !service_is_running(service, [])
}
