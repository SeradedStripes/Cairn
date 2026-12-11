module containerd

import db
import os
import time

fn test_deploy_sends_transformed_compose_and_image_override() {
	log_path := os.join_path(os.temp_dir(), 'cairn-compose-test-${os.getpid()}-${time.now().unix_nano()}.log')
	data_dir := os.join_path(os.temp_dir(), 'cairn-compose-data-${os.getpid()}-${time.now().unix_nano()}')
	fake := fake_compose_nerdctl(log_path, 0)!
	defer {
		os.rm(fake) or {}
		os.rm(log_path) or {}
		os.rmdir_all(data_dir) or {}
	}
	client := new(fake, '/tmp/containerd.sock', data_dir)
	client.deploy('services:\n  web:\n    labels:\n      - traefik.enable=true\n', db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
	}, db.Deployment{
		uid:   'dep1'
		image: 'registry.example.test/web:release-2'
	})!
	output := os.read_file(log_path)!
	assert output.contains('project=cairn-app1')
	assert output.contains('traefik.enable=true')
	assert output.contains('registry.example.test/web:release-2')
	assert output.contains('  "web":')
	assert output.contains('up --detach --pull always web')
}

fn test_deploy_reports_nerdctl_compose_failure() {
	log_path := os.join_path(os.temp_dir(), 'cairn-compose-fail-test-${os.getpid()}-${time.now().unix_nano()}.log')
	data_dir := os.join_path(os.temp_dir(), 'cairn-compose-fail-data-${os.getpid()}-${time.now().unix_nano()}')
	fake := fake_compose_nerdctl(log_path, 7)!
	defer {
		os.rm(fake) or {}
		os.rm(log_path) or {}
		os.rmdir_all(data_dir) or {}
	}
	client := new(fake, '/tmp/containerd.sock', data_dir)
	client.deploy('services: {}\n', db.Service{
		app_uid: 'app1'
		name:    'web'
	}, db.Deployment{
		image: 'nginx'
	}) or {
		assert err.str().contains('nerdctl compose up failed')
		return
	}
	assert false, 'expected nerdctl compose to fail'
}

fn test_yaml_string_escapes_compose_scalars() {
	assert yaml_string('nginx"\nlabels: injected') == '"nginx\\"\\nlabels: injected"'
}

fn fake_compose_nerdctl(log_path string, exit_code int) !string {
	path := os.join_path(os.temp_dir(), 'cairn-fake-compose-${os.getpid()}-${time.now().unix_nano()}.sh')
	mut script := r'#!/bin/sh
set -eu
shift 2
[ "$1" = compose ]
shift
[ "$1" = --project-name ]
project=$2
shift 2
[ "$1" = -f ]
base=$2
shift 2
[ "$1" = -f ]
override=$2
shift 2
printf "project=%s\n" "$project" > "__LOG_PATH__"
cat "$base" >> "__LOG_PATH__"
printf "%s\n" "---override---" >> "__LOG_PATH__"
cat "$override" >> "__LOG_PATH__"
printf "args=%s\n" "$*" >> "__LOG_PATH__"
exit __EXIT_CODE__
'
	script = script.replace('__LOG_PATH__', log_path).replace('__EXIT_CODE__', exit_code.str())
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	return path
}
