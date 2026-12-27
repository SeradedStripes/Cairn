module containerd

import db
import os
import proxy
import time

const rolling_compose_source = 'services:\n  web:\n    image: nginx\n    expose: ["8080"]\n    depends_on:\n      db:\n        condition: service_healthy\n    labels:\n      traefik.http.routers.web.rule: "Host(`example.test`)"\n  db:\n    image: postgres:alpine\n    healthcheck:\n      test: ["CMD-SHELL", "pg_isready"]\n'

fn test_deploy_sends_transformed_compose_and_image_override() {
	log_path := os.join_path(os.temp_dir(), 'cairn-compose-test-${os.getpid()}-${time.now().unix_nano()}.log')
	data_dir := os.join_path(os.temp_dir(), 'cairn-compose-data-${os.getpid()}-${time.now().unix_nano()}')
	fake := fake_compose_nerdctl(log_path, 0, 0)!
	defer {
		os.rm(fake) or {}
		os.rm(log_path) or {}
		os.rmdir_all(data_dir) or {}
	}
	client := new(fake, '/tmp/containerd.sock', data_dir, false, '/tmp/traefik', 'cairn-traefik')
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
	fake := fake_compose_nerdctl(log_path, 7, 0)!
	defer {
		os.rm(fake) or {}
		os.rm(log_path) or {}
		os.rmdir_all(data_dir) or {}
	}
	client := new(fake, '/tmp/containerd.sock', data_dir, false, '/tmp/traefik', 'cairn-traefik')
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

fn test_update_pulls_latest_then_force_recreates() {
	log_path := os.join_path(os.temp_dir(), 'cairn-update-test-${os.getpid()}-${time.now().unix_nano()}.log')
	data_dir := os.join_path(os.temp_dir(), 'cairn-update-data-${os.getpid()}-${time.now().unix_nano()}')
	fake := fake_compose_nerdctl(log_path, 0, 0)!
	defer {
		os.rm(fake) or {}
		os.rm(log_path) or {}
		os.rmdir_all(data_dir) or {}
	}
	client := new(fake, '/tmp/containerd.sock', data_dir, false, '/tmp/traefik', 'cairn-traefik')
	client.update('services: {}\n', db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
	}, db.Deployment{
		uid:    'dep1'
		image:  'nginx:2'
		action: .update
	})!
	output := os.read_file(log_path)!
	pull_at := output.index('pull nginx:2') or { -1 }
	compose_at := output.index('project=') or { -1 }
	assert pull_at >= 0
	assert compose_at > pull_at
	assert output.contains('--force-recreate')
	assert output.contains('up --detach --pull always --force-recreate web')
}

fn test_update_reports_pull_failure_without_deploying() {
	log_path := os.join_path(os.temp_dir(), 'cairn-update-fail-test-${os.getpid()}-${time.now().unix_nano()}.log')
	data_dir := os.join_path(os.temp_dir(), 'cairn-update-fail-data-${os.getpid()}-${time.now().unix_nano()}')
	fake := fake_compose_nerdctl(log_path, 0, 3)!
	defer {
		os.rm(fake) or {}
		os.rm(log_path) or {}
		os.rmdir_all(data_dir) or {}
	}
	client := new(fake, '/tmp/containerd.sock', data_dir, false, '/tmp/traefik', 'cairn-traefik')
	client.update('services: {}\n', db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
	}, db.Deployment{
		uid:    'dep1'
		image:  'nginx:2'
		action: .update
	}) or {
		assert err.str().contains('nerdctl pull failed for nginx:2')
		output := os.read_file(log_path)!
		assert output.contains('pull nginx:2')
		assert !output.contains('--force-recreate')
		assert !output.contains('project=')
		return
	}
	assert false, 'expected nerdctl pull to fail'
}

fn test_update_rejects_empty_image() {
	client := new('/bin/true', '/tmp/containerd.sock', '/tmp/cairn-update-empty', false, '/tmp/traefik',
		'cairn-traefik')
	client.update('services: {}\n', db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
	}, db.Deployment{
		uid:    'dep1'
		action: .update
	}) or {
		assert err.str().contains('has no image to pull')
		return
	}
	assert false, 'expected empty image to be rejected'
}

fn test_prune_to_service_keeps_only_the_candidate_without_depends_on() {
	pruned := prune_to_service(rolling_compose_source, 'web')!
	assert pruned.contains('"web":')
	assert !pruned.contains('depends_on')
	assert !pruned.contains('postgres:alpine')
	assert !pruned.contains('db:')
}

fn test_yaml_string_escapes_compose_scalars() {
	assert yaml_string('nginx"\nlabels: injected') == '"nginx\\"\\nlabels: injected"'
}

fn test_rolling_deploy_starts_candidate_then_publishes_route_then_retires_old() {
	root := os.join_path(os.temp_dir(), 'cairn-rolling-test-${os.getpid()}-${time.now().unix_nano()}')
	data_dir := os.join_path(root, 'data')
	dynamic_dir := os.join_path(root, 'dynamic')
	log_path := os.join_path(root, 'nerdctl.log')
	os.mkdir_all(root)!
	fake := fake_rolling_nerdctl(log_path, false)!
	defer {
		os.rm(fake) or {}
		os.rmdir_all(root) or {}
	}
	service := db.Service{
		uid:       'svc1'
		app_uid:   'app1'
		name:      'web'
		rolling:   true
		http_host: 'example.test'
		http_port: 8080
	}
	deployment := db.Deployment{
		uid:   'dep1'
		image: 'nginx:2'
	}
	manager := proxy.new(dynamic_dir, 'cairn-traefik', true)
	transformed := manager.transform(rolling_compose_source, db.App{
		uid: 'app1'
	}, service, deployment)!
	client := new(fake, '/tmp/containerd.sock', data_dir, true, dynamic_dir, 'cairn-traefik')
	client.deploy(transformed, service, deployment)!
	log := os.read_file(log_path)!
	compose_at := log.index('compose --project-name') or { -1 }
	retire_at := log.index('rm --force old-container-id') or { -1 }
	assert compose_at >= 0
	assert retire_at > compose_at
	assert !log.contains('--no-deps')
	assert !log.contains('image: postgres:alpine')
	assert log.contains('cairn-svc1-dep1')
	assert log.contains('image: "nginx:2"')
	route := os.read_file(os.join_path(dynamic_dir, 'cairn-svc1.yaml'))!
	assert route.contains('http://10.4.0.9:8080')
}

fn fake_routed_nerdctl(log_path string) !string {
	path := os.join_path(os.temp_dir(), 'cairn-fake-routed-${os.getpid()}-${time.now().unix_nano()}.sh')
	mut script := r'#!/bin/sh
set -eu
shift 2
if [ "$1" = network ]; then
	exit 0
fi
if [ "$1" = inspect ]; then
	printf "inspect %s\n" "$2" >> "__LOG_PATH__"
	cat <<JSON
[{"State":{"Status":"running"},"Config":{},"NetworkSettings":{"Networks":{"cairn-traefik":{"IPAddress":"10.4.0.9"}}}}]
JSON
	exit 0
fi
if [ "$1" = ps ]; then
	case "$*" in
	*--quiet*) printf "abc123\n" ;;
	*) printf "abc123|Up 1 second\n" ;;
	esac
	exit 0
fi
if [ "$1" = compose ]; then
	shift
	project=$2
	shift 2
	base=$2
	shift 2
	override=$2
	shift 2
	printf "compose --project-name %s %s\n" "$project" "$*" >> "__LOG_PATH__"
	cat "$base" >> "__LOG_PATH__"
	cat "$override" >> "__LOG_PATH__"
	exit 0
fi
printf "unexpected nerdctl command: %s\n" "$*" >&2
exit 2
'
	script = script.replace('__LOG_PATH__', log_path)
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	return path
}

fn test_routed_non_rolling_deploy_publishes_route() {
	root := os.join_path(os.temp_dir(), 'cairn-routed-test-${os.getpid()}-${time.now().unix_nano()}')
	data_dir := os.join_path(root, 'data')
	dynamic_dir := os.join_path(root, 'dynamic')
	log_path := os.join_path(root, 'nerdctl.log')
	os.mkdir_all(root)!
	fake := fake_routed_nerdctl(log_path)!
	defer {
		os.rm(fake) or {}
		os.rmdir_all(root) or {}
	}
	service := db.Service{
		uid:        'svc1'
		app_uid:    'app1'
		name:       'web'
		rolling:    false
		tcp_routes: 'dns-tcp:53'
		udp_routes: 'dns-udp:5353'
	}
	deployment := db.Deployment{
		uid:   'dep1'
		image: 'nginx:2'
	}
	manager := proxy.new(dynamic_dir, 'cairn-traefik', true)
	transformed := manager.transform('services:\n  web:\n    image: nginx\n    expose: ["53"]\n',
		db.App{ uid: 'app1' }, service, deployment)!
	client := new(fake, '/tmp/containerd.sock', data_dir, true, dynamic_dir, 'cairn-traefik')
	client.deploy(transformed, service, deployment)!
	log := os.read_file(log_path)!
	assert log.contains('compose --project-name cairn-app1')
	assert !log.contains('cairn-svc1-dep1')
	route := os.read_file(os.join_path(dynamic_dir, 'cairn-svc1.yaml'))!
	assert route.contains('10.4.0.9:53')
	assert route.contains('10.4.0.9:5353')
}

fn test_routed_non_rolling_restart_redeploys_and_publishes_route() {
	root := os.join_path(os.temp_dir(), 'cairn-routed-restart-test-${os.getpid()}-${time.now().unix_nano()}')
	data_dir := os.join_path(root, 'data')
	dynamic_dir := os.join_path(root, 'dynamic')
	log_path := os.join_path(root, 'nerdctl.log')
	os.mkdir_all(root)!
	fake := fake_routed_nerdctl(log_path)!
	defer {
		os.rm(fake) or {}
		os.rmdir_all(root) or {}
	}
	service := db.Service{
		uid:        'svc1'
		app_uid:    'app1'
		name:       'web'
		rolling:    false
		tcp_routes: 'dns-tcp:53'
	}
	deployment := db.Deployment{
		uid:   'dep1'
		image: 'nginx:2'
	}
	manager := proxy.new(dynamic_dir, 'cairn-traefik', true)
	transformed := manager.transform('services:\n  web:\n    image: nginx\n    expose: ["53"]\n',
		db.App{ uid: 'app1' }, service, deployment)!
	client := new(fake, '/tmp/containerd.sock', data_dir, true, dynamic_dir, 'cairn-traefik')
	client.restart(transformed, service, deployment)!
	log := os.read_file(log_path)!
	assert log.contains('compose --project-name cairn-app1')
	route := os.read_file(os.join_path(dynamic_dir, 'cairn-svc1.yaml'))!
	assert route.contains('10.4.0.9:53')
}

fn test_rolling_deploy_removes_candidate_if_route_publish_fails() {
	root := os.join_path(os.temp_dir(), 'cairn-rolling-fail-test-${os.getpid()}-${time.now().unix_nano()}')
	data_dir := os.join_path(root, 'data')
	dynamic_dir := os.join_path(root, 'dynamic')
	log_path := os.join_path(root, 'nerdctl.log')
	os.mkdir_all(root)!
	os.write_file(dynamic_dir, 'not a directory')!
	fake := fake_rolling_nerdctl(log_path, false)!
	defer {
		os.rm(fake) or {}
		os.rmdir_all(root) or {}
	}
	service := db.Service{
		uid:       'svc1'
		app_uid:   'app1'
		name:      'web'
		rolling:   true
		http_host: 'example.test'
		http_port: 8080
	}
	deployment := db.Deployment{
		uid:   'dep1'
		image: 'nginx:2'
	}
	manager := proxy.new(dynamic_dir, 'cairn-traefik', true)
	transformed := manager.transform(rolling_compose_source, db.App{
		uid: 'app1'
	}, service, deployment)!
	client := new(fake, '/tmp/containerd.sock', data_dir, true, dynamic_dir, 'cairn-traefik')
	client.deploy(transformed, service, deployment) or {
		assert err.str().contains('dynamic')
		log := os.read_file(log_path)!
		assert log.contains('rm --force cairn-svc1-dep1')
		assert !log.contains('rm --force old-container-id')
		return
	}
	assert false, 'expected route publishing to fail'
}

fn test_inspect_state_reads_health_and_healthcheck_config() {
	healthy := inspect_state('[{"State":{"Status":"running","Health":{"Status":"healthy"}},"Config":{"Healthcheck":{"Test":["CMD","true"]}},"NetworkSettings":{"Networks":{"cairn-traefik":{"IPAddress":"10.4.0.9"}}}}]')!
	assert healthy.status == 'running'
	assert healthy.has_health
	assert healthy.health == 'healthy'
	assert healthy.network_ips['cairn-traefik'] or { '' } == '10.4.0.9'
	assert healthy.proxy_ip('cairn-traefik', 'candidate')! == '10.4.0.9'

	starting := inspect_state('[{"State":{"Status":"running"},"Config":{"Healthcheck":{"Test":["CMD","true"]}}}]')!
	assert starting.status == 'running'
	assert !starting.has_health
	assert starting.expects_health
	assert starting.health == ''

	plain := inspect_state('[{"State":{"Status":"running"},"Config":{}}]')!
	assert plain.status == 'running'
	assert !plain.has_health
	assert !plain.expects_health
	assert plain.proxy_ip('cairn-traefik', 'candidate') or {
		assert err.str().contains('no IPv4 address')
		''
	} == ''
	by_id := ReadyState{
		network_ips: {
			'abc123': '10.4.0.10'
		}
	}
	assert by_id.proxy_ip_matching('cairn-traefik', 'abc123', 'candidate')! == '10.4.0.10'
	assert by_id.proxy_ip_matching('cairn-traefik', 'missing', 'candidate') or {
		assert err.str().contains('no IPv4 address')
		''
	} == ''
	by_subnet := ReadyState{
		network_ips: {
			'unknown-eth0': '10.89.1.2'
			'unknown-eth1': '10.4.0.9'
		}
	}
	assert by_subnet.proxy_ip_in_subnets(['10.4.0.0/24'], 'cairn-traefik', 'candidate')! == '10.4.0.9'
	assert ip_in_subnet('10.4.0.9', '10.4.0.0/24')
	assert !ip_in_subnet('10.89.1.2', '10.4.0.0/24')
	assert !ip_in_subnet('10.4.0.9', 'bad-cidr')
}

fn test_rolling_deploy_removes_candidate_when_healthcheck_fails() {
	root := os.join_path(os.temp_dir(), 'cairn-rolling-unhealthy-test-${os.getpid()}-${time.now().unix_nano()}')
	data_dir := os.join_path(root, 'data')
	dynamic_dir := os.join_path(root, 'dynamic')
	log_path := os.join_path(root, 'nerdctl.log')
	os.mkdir_all(root)!
	fake := fake_rolling_nerdctl(log_path, true)!
	defer {
		os.rm(fake) or {}
		os.rmdir_all(root) or {}
	}
	service := db.Service{
		uid:       'svc1'
		app_uid:   'app1'
		name:      'web'
		rolling:   true
		http_host: 'example.test'
		http_port: 8080
	}
	deployment := db.Deployment{
		uid:   'dep1'
		image: 'nginx:2'
	}
	manager := proxy.new(dynamic_dir, 'cairn-traefik', true)
	transformed := manager.transform(rolling_compose_source, db.App{
		uid: 'app1'
	}, service, deployment)!
	client := new(fake, '/tmp/containerd.sock', data_dir, true, dynamic_dir, 'cairn-traefik')
	client.deploy(transformed, service, deployment) or {
		assert err.str().contains('healthcheck')
		log := os.read_file(log_path)!
		assert log.contains('rm --force cairn-svc1-dep1')
		assert !log.contains('rm --force old-container-id')
		return
	}
	assert false, 'expected unhealthy candidate to fail the deployment'
}

fn fake_compose_nerdctl(log_path string, exit_code int, pull_exit_code int) !string {
	path := os.join_path(os.temp_dir(), 'cairn-fake-compose-${os.getpid()}-${time.now().unix_nano()}.sh')
	mut script := r'#!/bin/sh
set -eu
shift 2
if [ "$1" = network ]; then
	exit 0
fi
if [ "$1" = pull ]; then
	printf "pull %s\n" "$2" >> "__LOG_PATH__"
	exit __PULL_EXIT_CODE__
fi
if [ "$1" = ps ]; then
	printf "abc123|Up 1 second\n"
	exit 0
fi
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
printf "project=%s\n" "$project" >> "__LOG_PATH__"
cat "$base" >> "__LOG_PATH__"
printf "%s\n" "---override---" >> "__LOG_PATH__"
cat "$override" >> "__LOG_PATH__"
printf "args=%s\n" "$*" >> "__LOG_PATH__"
exit __EXIT_CODE__
'
	script = script.replace('__LOG_PATH__', log_path).replace('__EXIT_CODE__', exit_code.str()).replace('__PULL_EXIT_CODE__', pull_exit_code.str())
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	return path
}

fn fake_rolling_nerdctl(log_path string, unhealthy bool) !string {
	path := os.join_path(os.temp_dir(), 'cairn-fake-rolling-${os.getpid()}-${time.now().unix_nano()}.sh')
	state_json := if unhealthy {
		'[{"State":{"Status":"running","Health":{"Status":"unhealthy"}},"Config":{"Healthcheck":{"Test":["CMD","false"]}},"NetworkSettings":{"Networks":{"cairn-traefik":{"IPAddress":"10.4.0.9"}}}}]'
	} else {
		'[{"State":{"Status":"running"},"Config":{},"NetworkSettings":{"Networks":{"cairn-traefik":{"IPAddress":"10.4.0.9"}}}}]'
	}
	mut script := r'#!/bin/sh
set -eu
shift 2
	if [ "$1" = network ]; then
		if [ "$2" = inspect ]; then
			exit 0
		fi
	if [ "$2" = create ]; then
		printf "network create %s\n" "$3" >> "__LOG_PATH__"
		exit 0
	fi
fi
if [ "$1" = inspect ]; then
	printf "inspect %s\n" "$2" >> "__LOG_PATH__"
	cat <<__JSON__
__STATE_JSON__
__JSON__
	exit 0
fi
if [ "$1" = ps ]; then
	printf "ps %s\n" "$*" >> "__LOG_PATH__"
	printf "old-container-id\n"
	exit 0
fi
if [ "$1" = compose ]; then
	shift
	project=$2
	shift 2
	base=$2
	shift 2
	override=$2
	shift 2
	printf "compose --project-name %s %s\n" "$project" "$*" >> "__LOG_PATH__"
	cat "$base" >> "__LOG_PATH__"
	cat "$override" >> "__LOG_PATH__"
	exit 0
fi
if [ "$1" = rm ]; then
	printf "rm --force %s\n" "$*" >> "__LOG_PATH__"
	exit 0
fi
printf "unexpected nerdctl command: %s\n" "$*" >&2
exit 2
'
	script = script.replace('__LOG_PATH__', log_path).replace('__STATE_JSON__', state_json)
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	return path
}

fn test_write_compose_files_writes_app_env() {
	data_dir := os.join_path(os.temp_dir(), 'cairn-env-test-${os.getpid()}-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(data_dir) or {}
	}
	client := new('/bin/true', '/tmp/containerd.sock', data_dir, false, '/tmp/traefik', 'cairn-traefik')
	service := db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'web'
	}
	deployment := db.Deployment{
		uid: 'dep1'
		env: 'FOO=bar\n'
	}
	client.write_compose_files('services: {}\n', service, deployment)!
	env_path := os.join_path(data_dir, 'apps', 'app1', '.env')
	assert os.read_file(env_path)! == 'FOO=bar\n'

	empty := db.Deployment{
		uid: 'dep2'
	}
	// An empty env still leaves an (empty) .env file behind.
	// Compose may reference it, and a missing file fails compose up.
	client.write_compose_files('services: {}\n', service, empty)!
	assert os.exists(env_path)
	assert os.read_file(env_path)! == ''
}

fn test_parse_container_inspect_disk_fields() {
	output := '[{"Name":"/cairn-app1-web-1","Id":"abc123def456","Image":"sha256:img1","Config":{"Image":"nginx:alpine"},"GraphDriver":{"Data":{"UpperDir":"/var/lib/containerd/snapshots/9","MergedDir":"/var/lib/containerd/snapshots/9/fs"}},"Mounts":[{"Source":"/host/data","Destination":"/data","Type":"bind"},{"Source":"/var/lib/vol","Destination":"/vol","Type":"volume"}]},{"Name":"/cairn-traefik","Id":"def456","Config":{"Image":"traefik:latest"}}]'
	inspects := parse_container_inspect(output)
	assert inspects.len == 2
	assert inspects[0].name == 'cairn-app1-web-1'
	assert inspects[0].image == 'nginx:alpine'
	assert inspects[0].merged_dir == '/var/lib/containerd/snapshots/9/fs'
	assert inspects[0].upper_dir == '/var/lib/containerd/snapshots/9'
	assert inspects[1].merged_dir == '' && inspects[1].upper_dir == ''
	assert inspects[0].mounts.len == 2
	assert inspects[0].mounts[0].destination == '/data' && inspects[0].mounts[0].typ == 'bind'
	assert inspects[1].name == 'cairn-traefik'
	assert parse_container_inspect('not json').len == 0
}

fn test_parse_overlay_upperdir() {
	content := '36 35 98:0 / /mnt rw,noatime - ext3 /dev/root rw,errors=continue\n' +
		'40 35 0:52 / / rw,relatime - overlay overlay rw,lowerdir=/snap/1/fs:/snap/2/fs,upperdir=/snap/3/fs,workdir=/snap/3/work\n'
	assert parse_overlay_upperdir(content) == '/snap/3/fs'
	assert parse_overlay_upperdir('') == ''
	assert parse_overlay_upperdir('1 2 3:4 / / rw - ext4 /dev/sda1 rw\n') == ''
}

fn test_parse_overlay_upperdir_at_mountpoint() {
	content := '40 35 0:52 / /run/mnt/abc rw,relatime - overlay overlay rw,lowerdir=/snap/1/fs,upperdir=/snap/9/fs,workdir=/snap/9/work\n' +
		'41 35 0:52 / / rw,relatime - overlay overlay rw,lowerdir=/snap/2/fs,upperdir=/snap/3/fs,workdir=/snap/3/work\n'
	assert parse_overlay_upperdir_at(content, '/run/mnt/abc') == '/snap/9/fs'
	assert parse_overlay_upperdir_at(content, '/') == '/snap/3/fs'
	assert parse_overlay_upperdir_at(content, '/missing') == ''
}

fn test_containers_all_includes_stopped() {
	path := os.join_path(os.temp_dir(), 'cairn-fake-psall-${os.getpid()}-${time.now().unix_nano()}.sh')
	script := r'#!/bin/sh
set -eu
shift 2
if [ "$1" = ps ]; then
	printf "abc123|demo-up|img|Up 2 hours\n"
	printf "def456|demo-down|img|Exited (0) 3 days ago\n"
	exit 0
fi
printf "unexpected nerdctl command: %s\n" "$*" >&2
exit 2
'
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	defer { os.rm(path) or {} }
	client := new(path, '/tmp/containerd.sock', '/tmp/cairn-psall-data', false, '/tmp/traefik',
		'cairn-traefik')
	containers := client.containers_all()!
	assert containers.len == 2
	assert containers[0].name == 'demo-up' && containers[0].status.starts_with('Up')
	assert containers[1].name == 'demo-down' && containers[1].status.starts_with('Exited')
}

fn test_locate_refs_falls_back_to_per_container_inspect() {
	path := os.join_path(os.temp_dir(), 'cairn-fake-locate-${os.getpid()}-${time.now().unix_nano()}.sh')
	script := r'#!/bin/sh
set -eu
shift 2
if [ "$1" = inspect ]; then
	if [ "$#" -gt 5 ]; then
		printf "demo1|%s\n" "$PPID"
		exit 0
	fi
	printf "%s\n" "$PPID"
	exit 0
fi
printf "unexpected nerdctl command: %s\n" "$*" >&2
exit 2
'
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	defer { os.rm(path) or {} }
	client := new(path, '/tmp/containerd.sock', '/tmp/cairn-locate-data', false, '/tmp/traefik',
		'cairn-traefik')
	refs, _, _ := client.locate_container_refs([
		Container{ id: 'zzzz1111aaaa2222', name: 'demo1' },
		Container{ id: 'zzzz3333bbbb4444', name: 'demo2' },
	])
	assert refs.len == 2
	assert refs[0].name == 'demo1' && refs[0].cgroup_path != ''
	assert refs[1].name == 'demo2' && refs[1].cgroup_path != ''
}

fn test_stats_merge_fills_missing_usage_and_counters() {
	containers := [
		Container{ id: 'abc123def4567890', name: 'cairn-app1-web-1' },
		Container{ id: 'def456abc1237890', name: 'cairn-traefik' },
	]
	stats := [
		ContainerStats{
			id:          'abc123'
			name:        'cairn-app1'
			cpu_percent: '10.0%'
			mem_usage:   '100MiB / 1GiB'
		},
		ContainerStats{
			id:          'def456'
			name:        'cairn-traefi'
			cpu_percent: '50.0%'
			mem_usage:   '900MiB / 1GiB'
		},
	]
	by_name := stats_by_name(containers, stats)
	assert by_name['cairn-app1-web-1'].mem_usage == '100MiB / 1GiB'
	assert by_name['cairn-traefik'].cpu_percent == '50.0%'
	assert parse_stats_percent('10.0%') == 10000
	assert parse_stats_percent(' 0.0% ') == 0
	assert parse_stats_mem('100MiB / 1GiB') == 100 * 1048576

	sampled_usage := [
		ContainerUsage{
			name:            'cairn-traefik'
			cpu_percent:     5.0
			mem_working_set: 52428800
		},
	]
	assert usage_needs_stats(containers, sampled_usage)
	usage := merge_stats_into_usage(by_name, sampled_usage)
	assert usage.len == 2
	assert usage[0].name == 'cairn-traefik' && usage[0].cpu_percent == 5.0
	assert usage[0].mem_working_set == 52428800
	assert usage[1].name == 'cairn-app1-web-1'
	assert usage[1].cpu_percent == 10.0 && usage[1].mem_working_set == 100 * 1048576

	sampled_counters := [
		ResourceCounter{
			name:           'cairn-traefik'
			cpu_usage_usec: 1000
			cpu_known:      true
		},
	]
	assert counters_need_stats(containers, sampled_counters)
	counters := merge_stats_into_counters(by_name, sampled_counters)
	assert counters.len == 2
	assert counters[0].cpu_known && !counters[0].cpu_rate_known
	assert counters[0].mem_known && counters[0].mem_working_set == 900 * 1048576
	assert counters[1].name == 'cairn-app1-web-1'
	assert !counters[1].cpu_known && counters[1].cpu_rate_known
	assert counters[1].cpu_rate_milli == 10000
	assert counters[1].mem_known && counters[1].mem_working_set == 100 * 1048576
	assert !usage_needs_stats(containers, usage)
	assert !counters_need_stats(containers, counters)
}

fn test_image_size_for_matches_suffix_names() {
	images := [
		ImageUsage{ name: 'docker.io/library/nginx:alpine', size_bytes: 1000 },
		ImageUsage{ name: 'ghcr.io/x/y:latest', size_bytes: 2000 },
	]
	mut size, mut found := image_size_for(images, 'nginx:alpine')
	assert found && size == 1000
	size, found = image_size_for(images, 'docker.io/library/nginx:alpine')
	assert found && size == 1000
	size, found = image_size_for(images, 'ghcr.io/x/y:latest')
	assert found && size == 2000
	_, found = image_size_for(images, 'missing:tag')
	assert !found
	_, found = image_size_for(images, '')
	assert !found
}

fn test_parse_image_sizes_and_du() {
	images := parse_image_sizes('abc123|docker.io/library/nginx|alpine|25.6 MB\ndef456|ghcr.io/x/y|latest|1.5 GiB\nbad line\n')
	assert images.len == 2
	assert images[0].name == 'docker.io/library/nginx:alpine'
	assert images[0].size_bytes == 25600000
	assert images[1].size_bytes == u64(1.5 * 1073741824)
	size, ok := parse_du_kb('1024\t/var/lib/containerd/snapshots/9/fs\n')
	assert size == 1048576 && ok
	_, bad_ok := parse_du_kb('garbage\n')
	assert !bad_ok
	assert parse_size_human('512 B') == 512
	assert parse_size_human('2 KB') == 2000
}

fn test_du_bytes_measures_directory() {
	dir := os.join_path(os.vtmp_dir(), 'cairn-du-test-${os.getpid()}')
	os.rmdir_all(dir) or {}
	defer { os.rmdir_all(dir) or {} }
	os.mkdir_all(dir)!
	os.write_file(dir + '/data', 'a'.repeat(100000))!
	size, ok := du_bytes(dir)
	assert ok && size >= 100000
}

fn test_parse_pid_lines() {
	pids := parse_pid_lines('/cairn-app1-web-1|1234\ncairn-traefik|5678\n\nbadline\nnope|abc\nghost|0\n')
	assert pids.len == 2
	assert pids['cairn-app1-web-1'] == 1234
	assert pids['cairn-traefik'] == 5678
	assert parse_pid_lines('').len == 0
}

fn test_container_network_counters_resolves_pids_in_batch() {
	path := os.join_path(os.temp_dir(), 'cairn-fake-netcounters-${os.getpid()}-${time.now().unix_nano()}.sh')
	script := r'#!/bin/sh
set -eu
shift 2
if [ "$1" = ps ]; then
	printf "id1|demo|img|Up\n"
	exit 0
fi
if [ "$1" = inspect ]; then
	printf "demo|1\n"
	exit 0
fi
printf "unexpected nerdctl command: %s\n" "$*" >&2
exit 2
'
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	defer { os.rm(path) or {} }
	client := new(path, '/tmp/containerd.sock', '/tmp/cairn-netcounters-data', false, '/tmp/traefik',
		'cairn-traefik')
	counters := client.container_network_counters()!
	assert counters.len == 1
	assert counters[0].name == 'demo'
}

fn test_parse_hostshared_marks_host_and_container_networks() {
	output := '[{"Name":"/cairn","HostConfig":{"NetworkMode":"host"}},{"Name":"/cairn-traefik","HostConfig":{"NetworkMode":"host"}},{"Name":"/app","HostConfig":{"NetworkMode":"cairn-app-abc"}},{"Name":"/sidecar","HostConfig":{"NetworkMode":"container:abc123"}}]'
	shared := parse_hostshared(output)
	assert shared['cairn']
	assert shared['cairn-traefik']
	assert !shared['app']
	assert shared['sidecar']
	assert parse_hostshared('not json').len == 0
}

fn test_parse_container_stats() {
	stats := parse_container_stats('abc123|cairn-app1-web-1|12.5%|128MiB / 1GiB|12.5%\n\ndef456|portainer|0.10%|64MiB / 2GiB|3.13%\n')
	assert stats.len == 2
	assert stats[0].name == 'cairn-app1-web-1'
	assert stats[0].cpu_percent == '12.5%'
	assert stats[0].mem_usage == '128MiB / 1GiB'
	assert stats[1].mem_percent == '3.13%'
}

fn test_parse_net_dev_filters_interfaces() {
	content := 'Inter-|   Receive                                                |  Transmit\n face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n    lo: 1000 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0\n  eth0: 60000 100 0 0 0 0 0 0 30000 50 0 0 0 0 0 0\nveth123: 999999 1 0 0 0 0 0 0 888888 1 0 0 0 0 0 0\n'
	all := parse_net_dev(content, false)
	assert all.len == 2
	assert all[0].name == 'eth0'
	assert all[0].rx_bytes == 60000
	assert all[0].tx_bytes == 30000
	physical := parse_net_dev(content, true)
	assert physical.len == 1
	assert physical[0].name == 'eth0'
}

fn test_parse_cgroup_path_and_stat_values() {
	assert parse_cgroup_path('12:memory:/docker/abc\n0::/system.slice/containerd.service/abc\n') == '/system.slice/containerd.service/abc'
	assert parse_cgroup_path('12:memory:/docker/abc\n') == ''
	assert parse_stat_value('inactive_file 4096\nanon 8192\n', 'inactive_file') == 4096
	assert parse_stat_value('anon 8192\n', 'inactive_file') == 0
	usage, ok := parse_cpu_usage_usec('usage_usec 12345\nuser_usec 1\n')
	assert usage == 12345 && ok
}

fn test_working_set_and_cpu_percent_between() {
	assert working_set(10000, 4000) == 6000
	assert working_set(10000, 10000) == 0
	assert working_set(10000, 20000) == 0
	assert cpu_percent_between(1000000, 1500000, 1000000.0) == 50.0
	assert cpu_percent_between(0, 500000, 1000000.0) == 50.0
	assert cpu_percent_between(500000, 0, 1000000.0) == 0.0
	assert cpu_percent_between(0, 500000, 0.0) == 0.0
}

fn test_cgroup_path_matches_container_id() {
	assert cgroup_path_matches('/system.slice/containerd-abc123def4567890.scope', 'abc123')
	assert cgroup_path_matches('/system.slice/containerd.service/abc123def4567890', 'abc123def4567890')
	assert !cgroup_path_matches('/user.slice/user-1000.slice', 'abc123')
	assert !cgroup_path_matches('/system.slice/abc', '')
}

fn test_sample_cgroup_usage_reads_fake_root() {
	pid := os.getpid()
	path := parse_cgroup_path(os.read_file('/proc/${pid}/cgroup')!)
	assert path != ''
	root := os.join_path(os.vtmp_dir(), 'cairn-cgroup-test-${pid}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	container_dir := root + path
	os.mkdir_all(container_dir)!
	os.write_file(root + '/memory.current', '1073741824\n')!
	os.write_file(root + '/memory.stat', 'inactive_file 268435456\n')!
	os.write_file(root + '/cpu.stat', 'usage_usec 1000000\n')!
	os.write_file(container_dir + '/memory.current', '104857600\n')!
	os.write_file(container_dir + '/memory.stat', 'inactive_file 10485760\n')!
	os.write_file(container_dir + '/cpu.stat', 'usage_usec 500000\n')!
	sample := sample_cgroup_usage(root, [PidRef{
		name:        'demo-web'
		cgroup_path: path
	}])
	assert sample.available && sample.mem_available && sample.cpu_available
	assert sample.mem_working_set == 805306368
	assert sample.cpu_percent == 0.0
	assert sample.containers.len == 1
	assert sample.containers[0].name == 'demo-web'
	assert sample.containers[0].mem_working_set == 94371840

	empty_root := os.join_path(os.vtmp_dir(), 'cairn-cgroup-empty-${pid}')
	os.mkdir_all(empty_root)!
	defer { os.rmdir_all(empty_root) or {} }
	missing := sample_cgroup_usage(empty_root, [PidRef{
		name:        'demo-web'
		cgroup_path: path
	}])
	assert !missing.available && !missing.mem_available && !missing.cpu_available
}

fn test_read_resource_counters_keeps_cpu_when_memory_current_missing() {
	pid := os.getpid()
	path := parse_cgroup_path(os.read_file('/proc/${pid}/cgroup')!)
	root := os.join_path(os.vtmp_dir(), 'cairn-resource-counters-stat-${pid}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	container_dir := root + path
	os.mkdir_all(container_dir)!
	os.write_file(root + '/memory.stat', 'anon 1073741824\nfile 536870912\ninactive_file 268435456\n')!
	os.write_file(root + '/cpu.stat', 'usage_usec 2000000\n')!
	os.write_file(container_dir + '/memory.stat', 'anon 104857600\nfile 52428800\ninactive_file 10485760\n')!
	os.write_file(container_dir + '/cpu.stat', 'usage_usec 500000\n')!
	counters := read_resource_counters(root, [PidRef{
		name:        'demo-web'
		cgroup_path: path
	}])
	assert counters.available && counters.root_cpu_known && counters.root_mem_known
	assert counters.containers.len == 1
	assert counters.containers[0].cpu_known && counters.containers[0].cpu_usage_usec == 500000
	assert counters.containers[0].mem_known && counters.containers[0].mem_working_set == 146800640
	assert counters.root_mem == 1342177280
}

fn test_read_resource_counters_reads_fake_root() {
	pid := os.getpid()
	path := parse_cgroup_path(os.read_file('/proc/${pid}/cgroup')!)
	root := os.join_path(os.vtmp_dir(), 'cairn-resource-counters-${pid}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	container_dir := root + path
	os.mkdir_all(container_dir)!
	os.write_file(root + '/memory.current', '1073741824\n')!
	os.write_file(root + '/memory.stat', 'inactive_file 268435456\n')!
	os.write_file(root + '/cpu.stat', 'usage_usec 2000000\n')!
	os.write_file(container_dir + '/memory.current', '104857600\n')!
	os.write_file(container_dir + '/memory.stat', 'inactive_file 10485760\n')!
	os.write_file(container_dir + '/cpu.stat', 'usage_usec 500000\n')!
	counters := read_resource_counters(root, [PidRef{
		name:        'demo-web'
		cgroup_path: path
	}])
	assert counters.available && counters.root_cpu_known && counters.root_mem_known
	assert counters.root_cpu_usec == 2000000
	assert counters.root_mem == 805306368
	assert counters.containers.len == 1
	assert counters.containers[0].cpu_usage_usec == 500000
	assert counters.containers[0].mem_working_set == 94371840

	empty_root := os.join_path(os.vtmp_dir(), 'cairn-resource-counters-empty-${pid}')
	os.mkdir_all(empty_root)!
	defer { os.rmdir_all(empty_root) or {} }
	missing := read_resource_counters(empty_root, [PidRef{
		name:        'demo-web'
		cgroup_path: path
	}])
	assert !missing.available && missing.containers.len == 0
}

fn test_is_cni_race_error_matches_firewall_chain_collision() {
	assert is_cni_race_error('failed to call cni.Setup: plugin type="firewall" failed (add): running [iptables -N CNI-ADMIN]: CHAIN_USER_ADD failed (File exists)')
	assert !is_cni_race_error('nerdctl compose up failed: some other error')
	assert !is_cni_race_error('')
}

fn test_is_transient_deploy_error_matches_pull_resets_and_cni_races() {
	assert is_transient_deploy_error('failed to call cni.Setup: plugin type="firewall" failed (add): CHAIN_USER_ADD failed (File exists)')
	assert is_transient_deploy_error('failed to copy: httpReadSeeker: failed open: failed to do request: Get "https://production.cloudfront.docker.com/...": read: connection reset by peer')
	assert !is_transient_deploy_error('env file /var/lib/cairn/apps/.env not found: no such file or directory')
	assert !is_transient_deploy_error('nerdctl compose up failed: some other error')
	assert !is_transient_deploy_error('')
}

fn test_deploy_fails_when_container_exits_immediately() {
	log_path := os.join_path(os.temp_dir(), 'cairn-exit-test-${os.getpid()}-${time.now().unix_nano()}.log')
	data_dir := os.join_path(os.temp_dir(), 'cairn-exit-data-${os.getpid()}-${time.now().unix_nano()}')
	path := os.join_path(os.temp_dir(), 'cairn-fake-exit-${os.getpid()}-${time.now().unix_nano()}.sh')
	mut script := r'#!/bin/sh
set -eu
shift 2
if [ "$1" = network ]; then
	exit 0
fi
if [ "$1" = compose ]; then
	printf "compose ok\n" >> "__LOG_PATH__"
	exit 0
fi
if [ "$1" = ps ]; then
	printf "abc123|Exited (1) 3 seconds ago\n"
	exit 0
fi
if [ "$1" = logs ]; then
	printf "postgres: error: database files are incompatible\n"
	exit 0
fi
exit 2
'
	script = script.replace('__LOG_PATH__', log_path)
	os.write_file(path, script)!
	os.chmod(path, 0o755)!
	defer {
		os.rm(path) or {}
		os.rm(log_path) or {}
		os.rmdir_all(data_dir) or {}
	}
	client := new(path, '/tmp/containerd.sock', data_dir, false, '/tmp/traefik', 'cairn-traefik')
	client.deploy('services: {}\n', db.Service{
		uid:     'svc1'
		app_uid: 'app1'
		name:    'db'
	}, db.Deployment{
		uid:   'dep1'
		image: 'postgres:18'
	}) or {
		assert err.str().contains('is not running after deploy')
		assert err.str().contains('Exited (1)')
		assert err.str().contains('database files are incompatible')
		return
	}
	assert false, 'expected deploy to fail when the container exits'
}

fn test_parse_compose_ps_rows() {
	rows := parse_compose_ps('abc123|Up 5 seconds\ndef456|Exited (0) 1 minute ago\n')
	assert rows.len == 2
	assert rows[0].id == 'abc123'
	assert rows[0].status.starts_with('Up')
	assert rows[1].status.starts_with('Exited')
	assert parse_compose_ps('').len == 0
	assert parse_compose_ps('garbage line\n').len == 0
}
