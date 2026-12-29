module web

import auth
import containerd
import db
import net.http
import time
import updater

struct TestStore {
mut:
	users            map[string]db.User
	sessions         map[string]db.Session
	app_data         []db.AppSummary
	env_data         map[string]string
	settings_data    map[string]string
	entrypoint_data  map[string]string
	network_data     []db.NetworkSample
	resource_data    []db.ResourceSample
	disk_data        []db.DiskSample
	service_data     map[string][]db.Service
	deployment_data  map[string][]db.Deployment
	recent_data      []db.DeploymentSummary
	api_token_data   map[string]db.ApiToken
	api_token_hashes map[string]string
	onion_data       map[string]db.OnionIdentity
}

fn new_test_store() TestStore {
	return TestStore{
		users:           map[string]db.User{}
		sessions:        map[string]db.Session{}
		env_data:        map[string]string{}
		settings_data:   map[string]string{}
		entrypoint_data: map[string]string{}
		service_data:    map[string][]db.Service{}
		deployment_data: map[string][]db.Deployment{}
		onion_data:      map[string]db.OnionIdentity{}
	}
}

fn (mut s TestStore) admin_count() !int {
	mut count := 0
	for _, user in s.users {
		if user.is_admin {
			count++
		}
	}
	return count
}

fn (mut s TestStore) create_user(team string, username string, password_hash string, is_admin bool) !string {
	for _, user in s.users {
		if user.username == username {
			return error('UNIQUE constraint failed: users.username')
		}
	}
	uid := db.new_uid()!
	s.users[uid] = db.User{
		uid:           uid
		team:          team
		username:      username
		password_hash: password_hash
		is_admin:      is_admin
		created_at:    '2026-01-01T00:00:00.000Z'
		updated_at:    '2026-01-01T00:00:00.000Z'
	}
	return uid
}

fn (mut s TestStore) user_by_uid(uid string) !db.User {
	return s.users[uid] or { error('user not found: ${uid}') }
}

fn (mut s TestStore) user_by_username(username string) !db.User {
	for _, user in s.users {
		if user.username == username {
			return user
		}
	}
	return error('user not found: ${username}')
}

fn (mut s TestStore) create_session(token_hash string, user_uid string, expires_at string) ! {
	s.sessions[token_hash] = db.Session{
		token_hash: token_hash
		user_uid:   user_uid
		created_at: '2026-01-01T00:00:00.000Z'
		expires_at: expires_at
	}
}

fn (mut s TestStore) session_by_token_hash(token_hash string) !db.Session {
	return s.sessions[token_hash] or { error('session not found') }
}

fn (mut s TestStore) delete_session(token_hash string) ! {
	s.sessions.delete(token_hash)
}

fn (mut s TestStore) delete_expired_sessions() ! {}

fn (s TestStore) app_summaries() ![]db.AppSummary {
	return s.app_data
}

fn (s TestStore) app_by_uid(uid string) !db.App {
	for app in s.app_data {
		if app.uid == uid {
			return db.App{
				uid:         app.uid
				name:        app.name
				description: app.description
				compose:     app.compose
				env:         s.env_data[app.uid] or { '' }
				created_at:  app.created_at
				updated_at:  app.updated_at
			}
		}
	}
	return error('app not found: ${uid}')
}

fn (s TestStore) services(app_uid string) ![]db.Service {
	return s.service_data[app_uid] or { []db.Service{} }
}

fn (s TestStore) all_services() ![]db.Service {
	mut services := []db.Service{}
	for _, app_services in s.service_data {
		services << app_services
	}
	return services
}

fn (s TestStore) service_by_uid(uid string) !db.Service {
	for _, services in s.service_data {
		for service in services {
			if service.uid == uid {
				return service
			}
		}
	}
	return error('service not found: ${uid}')
}

fn (s TestStore) deployments(app_uid string) ![]db.Deployment {
	return s.deployment_data[app_uid] or { []db.Deployment{} }
}

fn (mut s TestStore) create_app_with_services(name string, description string, compose string, services []db.NewService) !string {
	for app in s.app_data {
		if app.name == name {
			return error('UNIQUE constraint failed: apps.name')
		}
	}
	uid := db.new_uid()!
	s.app_data << db.AppSummary{
		uid:           uid
		name:          name
		description:   description
		compose:       compose
		created_at:    '2026'
		updated_at:    '2026'
		service_count: services.len
	}
	mut stored := []db.Service{cap: services.len}
	for service in services {
		stored << db.Service{
			uid:           db.new_uid()!
			app_uid:       uid
			name:          service.name
			image:         service.image
			rolling:       service.rolling
			desired_state: 'stopped'
			created_at:    '2026'
			updated_at:    '2026'
		}
	}
	s.service_data[uid] = stored
	return uid
}

fn (mut s TestStore) update_app(uid string, name string, description string, compose string) ! {
	for app in s.app_data {
		if app.name == name && app.uid != uid {
			return error('UNIQUE constraint failed: apps.name')
		}
	}
	for i in 0 .. s.app_data.len {
		if s.app_data[i].uid == uid {
			s.app_data[i] = db.AppSummary{
				uid:           uid
				name:          name
				description:   description
				compose:       compose
				created_at:    s.app_data[i].created_at
				updated_at:    s.app_data[i].updated_at
				service_count: s.app_data[i].service_count
			}
			return
		}
	}
	return error('app not found: ${uid}')
}

fn (mut s TestStore) update_app_env(uid string, env string) ! {
	if !s.has_app(uid) {
		return error('app not found: ${uid}')
	}
	s.env_data[uid] = env
}

fn (s TestStore) get_setting(key string) !string {
	return s.settings_data[key] or { '' }
}

fn (mut s TestStore) set_setting(key string, value string) ! {
	s.settings_data[key] = value
}

fn (s TestStore) traefik_entrypoints() ![]db.TraefikEntrypoint {
	mut names := s.entrypoint_data.keys()
	names.sort()
	mut entrypoints := []db.TraefikEntrypoint{cap: names.len}
	for name in names {
		entrypoints << db.TraefikEntrypoint{
			name:    name
			address: s.entrypoint_data[name]
		}
	}
	return entrypoints
}

fn (s TestStore) network_totals_for_scopes(scopes []string, since i64) ![]db.NetworkTotals {
	mut totals := []db.NetworkTotals{cap: scopes.len}
	for scope in scopes {
		mut rx := u64(0)
		mut tx := u64(0)
		for sample in s.network_data {
			if sample.scope == scope && sample.ts >= since {
				rx += sample.rx_delta
				tx += sample.tx_delta
			}
		}
		totals << db.NetworkTotals{ scope: scope, down: rx, up: tx }
	}
	return totals
}

fn (s TestStore) network_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]db.NetworkSeriesPoint {
	bucket := if bucket_seconds < 1 { i64(60) } else { bucket_seconds }
	mut points := []db.NetworkSeriesPoint{}
	for scope in scopes {
		mut by_bucket := map[i64]db.NetworkPoint{}
		for sample in s.network_data {
			if sample.scope != scope || sample.ts < since {
				continue
			}
			key := (sample.ts / bucket) * bucket
			point := by_bucket[key] or { db.NetworkPoint{ ts: key } }
			by_bucket[key] = db.NetworkPoint{
				ts: key
				rx: point.rx + sample.rx_delta
				tx: point.tx + sample.tx_delta
			}
		}
		mut keys := by_bucket.keys()
		keys.sort()
		for key in keys {
			point := by_bucket[key]
			points << db.NetworkSeriesPoint{ scope: scope, ts: point.ts, rx: point.rx, tx: point.tx }
		}
	}
	return points
}

fn (s TestStore) network_recent_for_scopes(scopes []string, since i64) ![]db.NetworkSample {
	mut result := []db.NetworkSample{}
	for scope in scopes {
		mut scoped := []db.NetworkSample{}
		for sample in s.network_data {
			if sample.scope == scope && sample.ts >= since {
				scoped << sample
			}
		}
		scoped.sort(a.ts > b.ts)
		result << scoped
	}
	return result
}

fn (s TestStore) network_scopes_with_prefix(prefix string) ![]string {
	mut seen := map[string]bool{}
	mut scopes := []string{}
	for sample in s.network_data {
		if sample.scope.starts_with(prefix) && !seen[sample.scope] {
			seen[sample.scope] = true
			scopes << sample.scope
		}
	}
	scopes.sort()
	return scopes
}

fn (s TestStore) network_first_ts(scope string) !i64 {
	mut first := i64(0)
	for sample in s.network_data {
		if sample.scope == scope && (first == 0 || sample.ts < first) {
			first = sample.ts
		}
	}
	return first
}

fn (s TestStore) resource_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]db.ResourceSeriesPoint {
	bucket := if bucket_seconds < 1 { i64(60) } else { bucket_seconds }
	mut points := []db.ResourceSeriesPoint{}
	for scope in scopes {
		mut sums := map[i64][]f64{}
		mut counts := map[i64]int{}
		for sample in s.resource_data {
			if sample.scope != scope || sample.ts < since {
				continue
			}
			key := (sample.ts / bucket) * bucket
			old := sums[key] or { [0.0, 0.0] }
			sums[key] = [old[0] + f64(sample.cpu_milli), old[1] + f64(sample.mem_bytes)]
			counts[key] = (counts[key] or { 0 }) + 1
		}
		mut keys := sums.keys()
		keys.sort()
		for key in keys {
			count := f64(counts[key] or { 1 })
			points << db.ResourceSeriesPoint{
				scope:     scope
				ts:        key
				cpu_milli: i64(sums[key][0] / count)
				mem_bytes: u64(sums[key][1] / count)
			}
		}
	}
	return points
}

fn (s TestStore) disk_series_for_scopes(scopes []string, since i64, bucket_seconds i64) ![]db.DiskSeriesPoint {
	bucket := if bucket_seconds < 1 { i64(60) } else { bucket_seconds }
	mut points := []db.DiskSeriesPoint{}
	for scope in scopes {
		mut sums := map[i64][]f64{}
		mut counts := map[i64]int{}
		for sample in s.disk_data {
			if sample.scope != scope || sample.ts < since {
				continue
			}
			key := (sample.ts / bucket) * bucket
			old := sums[key] or { [0.0, 0.0, 0.0] }
			sums[key] = [old[0] + f64(sample.rootfs_bytes), old[1] + f64(sample.writable_bytes),
				old[2] + f64(sample.mounts_bytes)]
			counts[key] = (counts[key] or { 0 }) + 1
		}
		mut keys := sums.keys()
		keys.sort()
		for key in keys {
			count := f64(counts[key] or { 1 })
			points << db.DiskSeriesPoint{
				scope:          scope
				ts:             key
				rootfs_bytes:   u64(sums[key][0] / count)
				writable_bytes: u64(sums[key][1] / count)
				mounts_bytes:   u64(sums[key][2] / count)
			}
		}
	}
	return points
}

fn (s TestStore) resource_first_ts() !i64 {
	mut first := i64(0)
	for sample in s.resource_data {
		if first == 0 || sample.ts < first {
			first = sample.ts
		}
	}
	return first
}

fn (s TestStore) disk_first_ts() !i64 {
	mut first := i64(0)
	for sample in s.disk_data {
		if first == 0 || sample.ts < first {
			first = sample.ts
		}
	}
	return first
}

fn (s TestStore) app_by_name(name string) !db.App {
	for app in s.app_data {
		if app.name == name {
			return db.App{
				uid:  app.uid
				name: app.name
			}
		}
	}
	return error('app not found: ${name}')
}

fn (s TestStore) api_tokens() ![]db.ApiToken {
	mut tokens := []db.ApiToken{}
	for _, token in s.api_token_data {
		tokens << token
	}
	tokens.sort(a.name < b.name)
	return tokens
}

fn (s TestStore) api_token_by_hash(token_hash string) !db.ApiToken {
	uid := s.api_token_hashes[token_hash] or { return error('api token not found') }
	return s.api_token_data[uid] or { error('api token not found') }
}

fn (mut s TestStore) create_api_token(name string, token_hash string, permissions string) !string {
	uid := 'tok${s.api_token_data.len + 1}'
	s.api_token_data[uid] = db.ApiToken{
		uid:         uid
		name:        name
		permissions: permissions
		created_at:  '2026'
	}
	s.api_token_hashes[token_hash] = uid
	return uid
}

fn (mut s TestStore) update_api_token_permissions(uid string, permissions string) ! {
	token := s.api_token_data[uid] or { return error('api token not found') }
	s.api_token_data[uid] = db.ApiToken{
		...token
		permissions: permissions
	}
}

fn (mut s TestStore) delete_api_token(uid string) ! {
	s.api_token_data.delete(uid)
}

fn (mut s TestStore) upsert_traefik_entrypoint(name string, address string) ! {
	s.entrypoint_data[name] = address
}

fn (mut s TestStore) delete_traefik_entrypoint(name string) ! {
	s.entrypoint_data.delete(name)
}

fn (s TestStore) onion_identities() ![]db.OnionIdentity {
	mut identities := []db.OnionIdentity{cap: s.onion_data.len}
	for _, identity in s.onion_data {
		identities << identity
	}
	return identities
}

fn (mut s TestStore) ensure_onion_identity(uid string) !db.OnionIdentity {
	if identity := s.onion_data[uid] {
		return identity
	}
	identity := db.generate_onion_identity(uid)!
	s.onion_data[uid] = identity
	return identity
}

fn (mut s TestStore) update_service_settings(uid string, image string, rolling bool, http_host string, http_port int, tcp_routes string, udp_routes string, https_enabled bool, tor_enabled bool, tor_port int) ! {
	for app_uid, services in s.service_data {
		for i in 0 .. services.len {
			if services[i].uid == uid {
				old := services[i]
				mut stored := services.clone()
				stored[i] = db.Service{
					uid:           old.uid
					app_uid:       old.app_uid
					name:          old.name
					image:         image
					rolling:       rolling
					desired_state: old.desired_state
					created_at:    old.created_at
					updated_at:    old.updated_at
					http_host:     http_host
					http_port:     http_port
					tcp_routes:    tcp_routes
					udp_routes:    udp_routes
					https:         https_enabled
					tor_enabled:   tor_enabled
					tor_port:      tor_port
				}
				s.service_data[app_uid] = stored
				return
			}
		}
	}
	return error('service not found: ${uid}')
}

fn (mut s TestStore) set_service_desired_state(uid string, desired_state string) ! {
	for app_uid, services in s.service_data {
		for i in 0 .. services.len {
			if services[i].uid == uid {
				mut stored := services.clone()
				stored[i] = db.Service{
					...services[i]
					desired_state: desired_state
				}
				s.service_data[app_uid] = stored
				return
			}
		}
	}
	return error('service not found: ${uid}')
}

fn (mut s TestStore) create_service(app_uid string, name string, image string, rolling bool) !string {
	if !s.has_app(app_uid) {
		return error('FOREIGN KEY constraint failed')
	}
	uid := db.new_uid()!
	mut services := s.service_data[app_uid] or { []db.Service{} }
	services << db.Service{
		uid:           uid
		app_uid:       app_uid
		name:          name
		image:         image
		rolling:       rolling
		desired_state: 'stopped'
		created_at:    '2026'
		updated_at:    '2026'
	}
	s.service_data[app_uid] = services
	for i in 0 .. s.app_data.len {
		if s.app_data[i].uid == app_uid {
			app := s.app_data[i]
			s.app_data[i] = db.AppSummary{
				uid:           app.uid
				name:          app.name
				description:   app.description
				compose:       app.compose
				created_at:    app.created_at
				updated_at:    app.updated_at
				service_count: app.service_count + 1
			}
		}
	}
	return uid
}

fn (mut s TestStore) create_deployment(app_uid string, service_uid string, image string, action db.DeploymentAction) !string {
	uid := db.new_uid()!
	mut deployments := s.deployment_data[app_uid] or { []db.Deployment{} }
	deployments << db.Deployment{
		uid:         uid
		app_uid:     app_uid
		service_uid: service_uid
		image:       image
		status:      .pending
		action:      action
		created_at:  '2026'
	}
	s.deployment_data[app_uid] = deployments
	return uid
}

fn (s TestStore) has_app(uid string) bool {
	for app in s.app_data {
		if app.uid == uid {
			return true
		}
	}
	return false
}

fn (s TestStore) recent_deployments(limit int) ![]db.DeploymentSummary {
	if limit <= 0 {
		return error('limit must be positive')
	}
	if s.recent_data.len <= limit {
		return s.recent_data
	}
	return s.recent_data[..limit]
}

fn test_escape_html() {
	assert escape_html('<script>alert("x")</script>') == '&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;'
	assert escape_html('a & b') == 'a &amp; b'
	assert escape_html("it's") == 'it&#39;s'
}

fn test_unknown_path_returns_404() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/missing'))
	assert resp.status_code == 404
	assert resp.body.contains('Not found')
}

fn test_root_requires_login() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
}

fn test_server_page_requires_login() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/server'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
}

fn test_server_page_displays_current_server_metrics_and_update_controls() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/server'))
	assert resp.status_code == 200
	assert resp.body.contains('<h1>Server</h1>')
	assert resp.body.contains('Current server')
	assert resp.body.contains('Version')
	assert resp.body.contains('Uptime')
	assert resp.body.contains('CPU average')
	assert resp.body.contains('Memory')
	assert resp.body.contains('Check for updates')
	assert resp.body.contains('href="/server" aria-current="page"')
	assert resp.body.contains('action="/server/check-update"')
	assert resp.body.contains('class="update-action-hidden" method="post" action="/server/check-update"')
	assert resp.body.contains('data-live-url="/server/live"')
	assert resp.body.contains('data-live-interval="3000"')
	assert resp.body.contains('<script src="/live.js" defer></script>')
	assert resp.body.contains('<script src="/sidebar.js" defer></script>')
	assert resp.body.contains('data-main-sidebar-toggle')
	assert resp.body.contains('cairn-main-sidebar-collapsed')
	assert required_header(resp, .cache_control) == 'no-store'
}

fn test_server_live_returns_only_cards() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/server/live'))
	assert resp.status_code == 200
	assert resp.body.contains('Current server')
	assert resp.body.contains('Cairn updates')
	assert !resp.body.contains('<h1>Server</h1>')
	assert !resp.body.contains('<aside class="sidebar">')
	assert required_header(resp, .cache_control) == 'no-store'
}

fn test_server_live_requires_login() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/server/live'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
}

fn test_update_button_hides_when_available_version_matches_current() {
	info := ServerInfo{}
	same_version := updater.ServerUpdateStatus{
		status:            'available'
		current_version:   'v0.0.8'
		available_version: 'v0.0.8'
		message:           'A newer Cairn image is available.'
	}
	same_body := render_server_overview(info, same_version, 'admin', true)
	assert same_body.contains('class="update-action-hidden" method="post" action="/server/update"')
	// The current version is only in the info card, never repeated in the update card.
	assert !same_body.contains('Current version')
	// The available version row is hidden when it matches the current one.
	assert same_body.contains('class="version-row update-action-hidden"')

	newer_version := updater.ServerUpdateStatus{
		status:            'available'
		current_version:   'v0.0.8'
		available_version: 'v0.0.9'
		message:           'A newer Cairn image is available.'
	}
	newer_body := render_server_overview(info, newer_version, 'admin', true)
	assert newer_body.contains('class="" method="post" action="/server/update"')
	assert newer_body.contains('class="version-row"')
	assert newer_body.contains('v0.0.9')
}

fn test_server_update_action_requires_authentication() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(post_request('/server/check-update', ''))
	assert resp.status_code == 403
}

fn test_setup_page_when_no_admin() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/setup'))
	assert resp.status_code == 200
	assert resp.body.contains('Create the first administrator account')
	assert resp.body.contains('href="/style.css"')
	assert required_header(resp, .content_type) == 'text/html; charset=utf-8'
}

fn test_stylesheet_is_embedded_and_served() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/style.css'))
	assert resp.status_code == 200
	assert required_header(resp, .content_type) == 'text/css; charset=utf-8'
	assert resp.body.contains('color-scheme: dark')
	assert resp.body.contains('.sidebar')
	assert resp.body.contains('.table-wrap')
	assert resp.body.contains('html.app-sidebar-collapsed .app-nav-label')
	assert resp.body.contains('.app-shell:has(.app-dashboard) .main-content')
	assert resp.body.contains('overflow-x: hidden')
	assert resp.body.contains('font-family')
}

fn test_live_script_is_embedded_and_served() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/live.js'))
	assert resp.status_code == 200
	assert required_header(resp, .content_type) == 'text/javascript; charset=utf-8'
	assert resp.body.contains('data-live-url')
	assert resp.body.contains('setInterval')
	assert resp.body.contains('visibilitychange')
	assert resp.body.contains("redirect: 'manual'")
	assert resp.body.contains('openIndexes')
}

fn test_sidebar_script_is_embedded_and_served() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/sidebar.js'))
	assert resp.status_code == 200
	assert required_header(resp, .content_type) == 'text/javascript; charset=utf-8'
	assert resp.body.contains('cairn-main-sidebar-collapsed')
	assert resp.body.contains('cairn-app-sidebar-collapsed')
	assert resp.body.contains('data-main-sidebar-toggle')
	assert resp.body.contains('data-app-sidebar-toggle')
	assert resp.body.contains('localStorage')
}

fn test_new_app_script_is_embedded_and_served() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/new-app.js'))
	assert resp.status_code == 200
	assert required_header(resp, .content_type) == 'text/javascript; charset=utf-8'
	assert resp.body.contains('/apps/fetch-compose')
	assert resp.body.contains('Load from link')
	assert !resp.body.contains('detectServices')
	assert !resp.body.contains('rolling_')
}

struct TestComposeHandler {}

fn (handler TestComposeHandler) handle(req http.Request) http.Response {
	return match req.url {
		'/docker-compose.yml' {
			http.new_response(status: .ok, body: 'services:\n  web:\n    image: nginx\n')
		}
		else { http.new_response(status: .not_found, body: 'missing') }
	}
}

fn test_detect_services_reads_names_and_images() {
	detected := detect_services('services:\n  web:\n    image: nginx\n  db:\n    build: .\n')!
	assert detected.len == 2
	assert detected[0].name == 'db'
	assert detected[0].image == ''
	assert detected[1].name == 'web'
	assert detected[1].image == 'nginx'

	detect_services('hello') or {
		assert err.str().contains('at least one service')
		detect_services('services: {}\n') or {
			assert err.str().contains('at least one service')
			return
		}
		assert false, 'expected empty services to be rejected'
	}
	assert false, 'expected a document without services to be rejected'
}

fn test_fetch_compose_downloads_from_link() {
	mut compose_server := &http.Server{
		addr:                 '127.0.0.1:0'
		handler:              TestComposeHandler{}
		show_startup_message: false
	}
	serve_thread := spawn compose_server.listen_and_serve()
	compose_server.wait_till_running()!
	defer {
		compose_server.close()
		serve_thread.wait()
	}
	url := 'http://${compose_server.addr}/docker-compose.yml'
	body := fetch_compose(url)!
	assert body.contains('image: nginx')

	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	encoded := url.replace(':', '%3A').replace('/', '%2F')
	resp := server.handle(post_request('/apps/fetch-compose', 'url=${encoded}'))
	assert resp.status_code == 200
	assert resp.body.contains('image: nginx')
	assert required_header(resp, .cache_control) == 'no-store'

	rejected := server.handle(post_request('/apps/fetch-compose', 'url=ftp%3A%2F%2Fexample.test%2Fdocker-compose.yml'))
	assert rejected.status_code == 400
	assert rejected.body.contains('valid http:// or https://')
}

fn test_login_redirects_to_setup_when_no_admin() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/login'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/setup'
}

fn test_setup_rejects_mismatched_passwords() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(post_request('/setup', 'username=admin&password=longpassword123&confirm=otherpassword123'))
	assert resp.status_code == 400
	assert resp.body.contains('Passwords do not match.')
}

fn test_setup_rejects_short_password() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(post_request('/setup', 'username=admin&password=short&confirm=short'))
	assert resp.status_code == 400
	assert resp.body.contains('password must be 8 to 72 bytes')
}

fn test_setup_creates_admin_and_signs_in() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	resp := server.handle(post_request('/setup', 'username=admin&password=longpassword123&confirm=longpassword123'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/'
	token := cookie_value(required_header(resp, .set_cookie), auth.session_cookie)!
	assert token.len == 26
	index := server.handle(get_request_with_cookie('/', token))
	assert index.status_code == 200
	assert index.body.contains('<aside class="sidebar">')
	assert index.body.contains('<nav class="sidebar-nav"')
	assert index.body.contains('href="/" aria-current="page"')
	assert index.body.contains('href="/profile" aria-label="Profile"')
	assert index.body.contains('>Profile</span>')
	assert !index.body.contains('action="/logout"')
	assert index.body.contains('<h1>Apps</h1>')

	profile := server.handle(get_request_with_cookie('/profile', token))
	assert profile.status_code == 200
	assert profile.body.contains('<h1>Profile</h1>')
	assert profile.body.contains('<dd>admin</dd>')
	assert profile.body.contains('<dd>Administrator</dd>')
	assert profile.body.contains('action="/logout"')
	assert profile.body.contains('>Sign out</button>')
}

fn test_profile_page_requires_login() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/profile'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
}

fn test_login_rejects_bad_password() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	server.auth.register_admin('admin', 'longpassword123')!
	resp := server.handle(post_request('/login', 'username=admin&password=wrongpassword'))
	assert resp.status_code == 401
	assert resp.body.contains('Invalid username or password.')
	assert resp.body.contains('<body class="login-page">')
	assert resp.body.contains('class="login-card"')
	assert resp.body.contains('class="site-footer"')
	assert resp.body.contains('data-load-time')
}

fn test_login_sets_session_cookie() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	server.auth.register_admin('admin', 'longpassword123')!
	resp := server.handle(post_request('/login', 'username=admin&password=longpassword123'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/'
	token := cookie_value(required_header(resp, .set_cookie), auth.session_cookie)!
	assert token.len == 26
}

fn test_logout_clears_cookie() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	server.auth.register_admin('admin', 'longpassword123')!
	login := server.handle(post_request('/login', 'username=admin&password=longpassword123'))
	token := cookie_value(required_header(login, .set_cookie), auth.session_cookie)!
	resp := server.handle(post_request_with_cookie('/logout', '', token))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
	assert required_header(resp, .set_cookie).contains('Max-Age=0')
}

fn test_auth_disabled_shows_dashboard() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:           'app1'
			name:          'demo'
			compose:       ''
			created_at:    '2026'
			updated_at:    '2026'
			service_count: 2
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(get_request('/'))
	assert resp.status_code == 200
	assert resp.body.contains('<a href="/apps/app1">demo</a>')
	assert resp.body.contains('2 services')
	assert !resp.body.contains('Signed in as')
}

fn test_apps_page_uses_singular_service_count() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:           'app1'
			name:          'demo'
			created_at:    '2026'
			updated_at:    '2026'
			service_count: 1
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(get_request('/'))
	assert resp.status_code == 200
	assert resp.body.contains('1 service<')
	assert !resp.body.contains('1 services')
}

fn test_auth_disabled_login_redirects_home() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/login'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/'
}

fn test_apps_page_empty_state() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/'))
	assert resp.status_code == 200
	assert resp.body.contains('No apps yet.')
}

fn test_apps_page_escapes_names() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:           'app1'
			name:          '<script>alert(1)</script>'
			created_at:    '2026'
			updated_at:    '2026'
			service_count: 0
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(get_request('/'))
	assert resp.status_code == 200
	assert !resp.body.contains('<script>alert(1)</script>')
	assert resp.body.contains('&lt;script&gt;alert(1)&lt;/script&gt;')
}

fn test_app_detail_lists_services_and_deployments() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:           'app1'
			name:          'demo'
			compose:       'services: {}'
			created_at:    '2026'
			updated_at:    '2026'
			service_count: 1
		},
	]
	store.service_data['app1'] = [
		db.Service{
			uid:           'svc1'
			app_uid:       'app1'
			name:          'web'
			image:         'nginx'
			rolling:       true
			desired_state: 'running'
			created_at:    '2026'
			updated_at:    '2026'
		},
	]
	store.deployment_data['app1'] = [
		db.Deployment{
			uid:         'dep1'
			app_uid:     'app1'
			service_uid: 'svc1'
			image:       'nginx'
			status:      .succeeded
			created_at:  '2026'
			finished_at: '2026'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(get_request('/apps/app1'))
	assert resp.status_code == 200
	assert resp.body.contains('<h1>demo</h1>')
	assert resp.body.contains('services: {}')
	assert resp.body.contains('web')
	assert resp.body.contains('nginx')
	assert resp.body.contains('yes')
	assert resp.body.contains('<td>running</td>')
	assert !resp.body.contains('succeeded')
	assert resp.body.contains('href="/apps/app1/deployments"')

	deployments_page := server.handle(get_request('/apps/app1/deployments'))
	assert deployments_page.status_code == 200
	assert deployments_page.body.contains('<h1>Deployments</h1>')
	assert deployments_page.body.contains('succeeded')
	assert deployments_page.body.contains('deployment-error-row')
	assert deployments_page.body.contains('colspan="6"')
	assert !deployments_page.body.contains('<td>nginx</td>')
}

fn test_app_page_current_state_uses_live_containers_when_available() {
	mut store := seeded_app_store('running')
	mut server := new(auth.new(store, 1), store, false)
	server.set_container_lister(fn () ![]containerd.Container {
		return []
	})
	stopped := server.handle(get_request('/apps/app1'))
	assert stopped.body.contains('<td>stopped</td>')

	mut running_store := seeded_app_store('stopped')
	mut running_server := new(auth.new(running_store, 1), running_store, false)
	running_server.set_container_lister(fn () ![]containerd.Container {
		return [containerd.Container{ name: 'cairn-app1-web-1', status: 'Up' }]
	})
	running := running_server.handle(get_request('/apps/app1'))
	assert running.body.contains('<td>running</td>')
}

fn test_missing_app_returns_404() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(get_request('/apps/missing'))
	assert resp.status_code == 404
	assert resp.body.contains('Not found')
}

fn test_recent_deployments_page() {
	mut store := new_test_store()
	store.recent_data = [
		db.DeploymentSummary{
			uid:          'dep1'
			app_uid:      'app1'
			app_name:     'demo'
			service_uid:  'svc1'
			service_name: 'web'
			image:        'nginx'
			status:       .running
			created_at:   '2026'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(get_request('/deployments'))
	assert resp.status_code == 200
	assert resp.body.contains('<a href="/apps/app1">demo</a>')
	assert resp.body.contains('web')
	assert resp.body.contains('running')
	assert resp.body.contains('<td>-</td>')
}

fn test_new_app_page() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	resp := server.handle(get_request('/apps/new'))
	assert resp.status_code == 200
	assert resp.body.contains('<h1>New app</h1>')
	assert resp.body.contains('action="/apps"')
	assert resp.body.contains('name="description"')
	assert resp.body.contains('id="compose-url"')
	assert resp.body.contains('id="fetch-compose"')
	assert resp.body.contains('Load from link')
	assert resp.body.contains('id="compose-source"')
	assert !resp.body.contains('detected-services')
	assert !resp.body.contains('Rolling release')
	assert resp.body.contains('<script src="/new-app.js" defer></script>')
}

fn test_create_app_redirects_to_detail() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps', 'name=demo&description=A+demo+app&compose=services%3A%0A++web%3A%0A++++image%3A+nginx%0A++db%3A%0A++++image%3A+postgres'))
	assert resp.status_code == 303
	location := required_header(resp, .location)
	assert location.starts_with('/apps/')
	uid := location.all_after('/apps/')
	assert uid.len == 26
	services := store.services(uid)!
	assert services.len == 2
	assert services[0].name == 'db'
	assert services[0].image == 'postgres'
	assert !services[0].rolling
	assert services[0].desired_state == 'stopped'
	assert services[1].name == 'web'
	assert services[1].image == 'nginx'
	assert !services[1].rolling
	deployments := store.deployments(uid)!
	assert deployments.len == 0
	detail := server.handle(get_request(location))
	assert detail.status_code == 200
	assert detail.body.contains('<h1>demo</h1>')
	assert detail.body.contains('A demo app')
	assert detail.body.contains('nginx')
	assert detail.body.contains('postgres')
	assert detail.body.contains('<td>not deployed</td>')
	deployments_page := server.handle(get_request(location + '/deployments'))
	assert deployments_page.body.contains('No deployments yet.')
	list := server.handle(get_request('/'))
	assert list.status_code == 200
	assert list.body.contains('A demo app')
}

fn test_create_app_creates_services_with_rolling_off() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps', 'name=demo&compose=services%3A%0A++web%3A%0A++++image%3A+nginx%0A++db%3A%0A++++image%3A+postgres&rolling_web=1'))
	assert resp.status_code == 303
	uid := required_header(resp, .location).all_after('/apps/')
	services := store.services(uid)!
	assert services.len == 2
	assert services[0].name == 'db'
	assert !services[0].rolling
	assert services[1].name == 'web'
	assert !services[1].rolling
}

fn test_create_app_rejects_compose_without_services() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps', 'name=demo&compose=hello'))
	assert resp.status_code == 400
	assert resp.body.contains('Compose must define at least one service')
	assert store.app_data.len == 0
}

fn test_create_app_rejects_invalid_name() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps', 'name=bad+name&compose='))
	assert resp.status_code == 400
	assert resp.body.contains('Name must be')
	assert store.app_data.len == 0
}

fn test_create_app_error_escapes_input() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps', 'name=%3Cscript%3E&compose=%3Cb%3E'))
	assert resp.status_code == 400
	assert !resp.body.contains('<script>alert')
	assert resp.body.contains('&lt;script&gt;')
	assert resp.body.contains('&lt;b&gt;')
}

fn test_create_app_rejects_duplicate_name() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps', 'name=demo&compose=services%3A+%7Bweb%3A+%7Bimage%3A+nginx%7D%7D'))
	assert resp.status_code == 400
	assert resp.body.contains('An app with that name already exists.')
	assert store.app_data.len == 1
}

fn test_create_service_redirects_to_app() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services', 'name=web&image=nginx&rolling=1'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/apps/app1'
	services := store.services('app1')!
	assert services.len == 1
	assert services[0].name == 'web'
	assert services[0].image == 'nginx'
	assert services[0].rolling
	detail := server.handle(get_request('/apps/app1'))
	assert detail.status_code == 200
	assert detail.body.contains('nginx')
	assert detail.body.contains('/apps/app1/services/' + services[0].uid + '/deploy')
	assert services[0].desired_state == 'stopped'
}

fn test_create_service_rejects_missing_image() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services', 'name=web&image='))
	assert resp.status_code == 400
	assert resp.body.contains('Image must be')
}

fn test_deploy_service_queues_deployment() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	store.service_data['app1'] = [
		db.Service{
			uid:     'svc1'
			app_uid: 'app1'
			name:    'web'
			image:   'nginx'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services/svc1/deploy', ''))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/apps/app1'
	deployments := store.deployments('app1')!
	assert deployments.len == 1
	assert deployments[0].status == .pending
	assert deployments[0].image == 'nginx'
	assert store.services('app1')![0].desired_state == 'running'
}

fn test_update_service_queues_pull_and_redeploy() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	store.service_data['app1'] = [
		db.Service{
			uid:     'svc1'
			app_uid: 'app1'
			name:    'web'
			image:   'nginx:latest'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	detail := server.handle(get_request('/apps/app1'))
	assert detail.status_code == 200
	assert detail.body.contains('/apps/app1/services/svc1/update')
	assert detail.body.contains('Pull latest')
	resp := server.handle(post_request('/apps/app1/services/svc1/update', ''))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/apps/app1'
	deployments := store.deployments('app1')!
	assert deployments.len == 1
	assert deployments[0].action == .update
	assert deployments[0].status == .pending
	assert deployments[0].image == 'nginx:latest'
	assert store.services('app1')![0].desired_state == 'running'
}

fn test_update_service_rejects_empty_image() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	store.service_data['app1'] = [
		db.Service{
			uid:     'svc1'
			app_uid: 'app1'
			name:    'web'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services/svc1/update', ''))
	assert resp.status_code == 400
	assert resp.body.contains('has no image to pull')
	assert store.deployments('app1')!.len == 0
}

fn test_deploy_service_rejects_wrong_app() {
	mut store := new_test_store()
	store.service_data['app1'] = [
		db.Service{
			uid:     'svc1'
			app_uid: 'app1'
			name:    'web'
			image:   'nginx'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app2/services/svc1/deploy', ''))
	assert resp.status_code == 404
}

fn seeded_app_store(desired_state string) TestStore {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			compose:    'services: {}'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	store.service_data['app1'] = [
		db.Service{
			uid:           'svc1'
			app_uid:       'app1'
			name:          'web'
			image:         'nginx'
			desired_state: desired_state
			created_at:    '2026'
			updated_at:    '2026'
		},
	]
	return store
}

fn test_app_page_lifecycle_buttons_follow_desired_state() {
	mut stopped_store := seeded_app_store('stopped')
	mut stopped_server := new(auth.new(stopped_store, 1), stopped_store, false)
	stopped := stopped_server.handle(get_request('/apps/app1'))
	assert stopped.status_code == 200
	assert stopped.body.contains('action="/apps/app1/start"')
	assert !stopped.body.contains('action="/apps/app1/stop"')
	assert !stopped.body.contains('action="/apps/app1/restart"')
	assert !stopped.body.contains('disabled>Start')
	assert stopped.body.contains('href="/apps/app1/environment"')
	assert stopped.body.contains('>Environment</span>')
	assert stopped.body.contains('>Flipper</span>')
	assert !stopped.body.contains('<span class="app-nav-disabled" aria-disabled="true" aria-label="Metrics">')
	assert stopped.body.contains('>Storage</span>')
	assert stopped.body.contains('href="/apps/app1/settings"')
	assert stopped.body.contains('<span class="app-sidebar-title">demo</span>')

	mut running_store := seeded_app_store('running')
	mut running_server := new(auth.new(running_store, 1), running_store, false)
	running := running_server.handle(get_request('/apps/app1'))
	assert !running.body.contains('action="/apps/app1/start"')
	assert running.body.contains('action="/apps/app1/stop"')
	assert running.body.contains('action="/apps/app1/restart"')
	assert running.body.contains('data-app-sidebar-toggle')
}

fn test_app_stop_start_and_restart_queue_actions() {
	mut store := seeded_app_store('running')
	mut server := new(auth.new(store, 1), store, false)

	stop := server.handle(post_request('/apps/app1/stop', ''))
	assert stop.status_code == 303
	mut deployments := store.deployments('app1')!
	assert deployments.len == 1
	assert deployments[0].action == .stop
	assert store.services('app1')![0].desired_state == 'stopped'

	restart_stopped := server.handle(post_request('/apps/app1/restart', ''))
	assert restart_stopped.status_code == 400
	assert restart_stopped.body.contains('Start this app before restarting it.')

	start := server.handle(post_request('/apps/app1/start', ''))
	assert start.status_code == 303
	deployments = store.deployments('app1')!
	assert deployments.len == 2
	assert deployments[1].action == .deploy
	assert store.services('app1')![0].desired_state == 'running'

	restart := server.handle(post_request('/apps/app1/restart', ''))
	assert restart.status_code == 303
	deployments = store.deployments('app1')!
	assert deployments.len == 3
	assert deployments[2].action == .restart
	assert store.services('app1')![0].desired_state == 'running'
}

fn test_app_settings_page_table_and_service_editor() {
	mut store := seeded_app_store('stopped')
	mut server := new(auth.new(store, 1), store, false)
	page := server.handle(get_request('/apps/app1/settings'))
	assert page.status_code == 200
	// General info is in the table, the editor is a per-row card.
	assert page.body.contains('<td>web</td>')
	assert page.body.contains('service-edit-row')
	assert page.body.contains('action="/apps/app1/services/svc1/settings"')
	assert page.body.contains('name="http_host"')
	assert page.body.contains('name="http_port"')
	assert page.body.contains('name="tcp_routes"')
	assert page.body.contains('name="udp_routes"')
	assert page.body.contains('name="rolling"')
	assert page.body.contains('>Cancel</a>')

	saved := server.handle(post_request('/apps/app1/services/svc1/settings',
		'rolling=1&https=1&http_host=example.test&http_port=8080&tcp_routes=dns-tcp%3A53&udp_routes=dns-udp%3A53'))
	assert saved.status_code == 303
	assert required_header(saved, .location) == '/apps/app1/settings'
	service := store.services('app1')![0]
	assert service.rolling
	assert service.https
	assert service.http_host == 'example.test'
	assert service.http_port == 8080
	assert service.tcp_routes == 'dns-tcp:53'
	assert service.udp_routes == 'dns-udp:53'

	// Saving app fields must not clear the service routing.
	app_saved := server.handle(post_request('/apps/app1/settings',
		'name=demo&description=Updated+desc&compose=services%3A+%7Bweb%3A+%7Bimage%3A+nginx%7D%7D'))
	assert app_saved.status_code == 303
	assert store.app_data[0].description == 'Updated desc'
	after := store.services('app1')![0]
	assert after.rolling && after.http_host == 'example.test' && after.tcp_routes == 'dns-tcp:53'

	table := server.handle(get_request('/apps/app1/settings'))
	assert table.body.contains('<td>example.test:8080</td>')
	assert table.body.contains('<td>dns-tcp:53</td>')
	assert table.body.contains('<td>dns-udp:53</td>')
}

fn test_service_settings_rejects_rolling_without_routing() {
	mut store := seeded_app_store('stopped')
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services/svc1/settings', 'rolling=1'))
	assert resp.status_code == 400
	assert resp.body.contains('no routing configured')
	assert !store.services('app1')![0].rolling
}

fn test_service_settings_saves_routes_without_rolling() {
	mut store := seeded_app_store('stopped')
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services/svc1/settings',
		'https=1&http_host=example.test&http_port=8080&tcp_routes=dns-tcp%3A53&udp_routes=dns-udp%3A53'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/apps/app1/settings'
	service := store.services('app1')![0]
	assert !service.rolling
	assert service.https
	assert service.http_host == 'example.test'
	assert service.http_port == 8080
	assert service.tcp_routes == 'dns-tcp:53'
	assert service.udp_routes == 'dns-udp:53'
}

fn test_service_settings_rejects_https_without_http_host() {
	mut store := seeded_app_store('stopped')
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services/svc1/settings', 'https=1'))
	assert resp.status_code == 400
	assert resp.body.contains('HTTPS requires an HTTP host')
	assert !store.services('app1')![0].https
}

fn test_service_settings_tor_saves_identity_and_hostname() {
	mut store := seeded_app_store('stopped')
	mut server := new(auth.new(store, 1), store, false)

	rejected := server.handle(post_request('/apps/app1/services/svc1/settings', 'tor=1'))
	assert rejected.status_code == 400
	assert rejected.body.contains('Tor port must be between 1 and 65535')
	assert !store.services('app1')![0].tor_enabled

	saved := server.handle(post_request('/apps/app1/services/svc1/settings',
		'tor=1&tor_port=25565'))
	assert saved.status_code == 303
	service := store.services('app1')![0]
	assert service.tor_enabled && service.tor_port == 25565
	assert 'svc1' in store.onion_data
	identity := store.onion_data['svc1']!
	assert identity.hostname.ends_with('.onion')
	assert identity.hostname.len == 62
	assert identity.private_key.starts_with('ED25519-V3:')

	page := server.handle(get_request('/apps/app1/settings'))
	assert page.body.contains('name="tor"')
	assert page.body.contains('name="tor_port"')
	assert page.body.contains(identity.hostname)

	// Saving again keeps the same identity and hostname.
	again := server.handle(post_request('/apps/app1/services/svc1/settings',
		'tor=1&tor_port=25566'))
	assert again.status_code == 303
	assert store.onion_data['svc1'].hostname == identity.hostname
	assert store.services('app1')![0].tor_port == 25566
}

fn test_service_settings_turns_rolling_off_and_clears_routing() {
	mut store := seeded_app_store('stopped')
	store.service_data['app1'][0] = db.Service{
		...store.service_data['app1'][0]
		rolling:    true
		https:      true
		http_host:  'example.test'
		http_port:  8080
		tcp_routes: 'dns-tcp:53'
	}
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/services/svc1/settings', ''))
	assert resp.status_code == 303
	service := store.services('app1')![0]
	assert !service.rolling
	assert !service.https
	assert service.http_host == ''
	assert service.http_port == 0
	assert service.tcp_routes == ''
}

fn test_environment_page_manual_save_and_upload() {
	mut store := seeded_app_store('stopped')
	mut server := new(auth.new(store, 1), store, false)
	page := server.handle(get_request('/apps/app1/environment'))
	assert page.status_code == 200
	assert page.body.contains('enctype="multipart/form-data"')
	assert page.body.contains('name="envfile"')
	assert page.body.contains('Upload .env')
	assert page.body.contains('name="env"')
	assert page.body.contains('No variables yet.')

	saved := server.handle(post_request('/apps/app1/environment',
		'env=FOO%3Dbar%0A%23+a+comment%0AEMPTY%3D'))
	assert saved.status_code == 303
	assert store.app_by_uid('app1')!.env == 'FOO=bar\n# a comment\nEMPTY='

	shown := server.handle(get_request('/apps/app1/environment'))
	assert shown.body.contains('<td>FOO</td>')
	// Values are editable now, masked by the password input type.
	assert shown.body.contains('type="password" name="value" value="bar"')
	assert !shown.body.contains('<td>bar</td>')

	boundary := '----cairntestboundary'
	body := '--${boundary}\r\nContent-Disposition: form-data; name="envfile"; filename=".env"\r\nContent-Type: text/plain\r\n\r\nUPLOADED=yes\r\n--${boundary}--\r\n'
	mut upload := post_request('/apps/app1/environment/upload', body)
	upload.header.add(.content_type, 'multipart/form-data; boundary=${boundary}')
	uploaded := server.handle(upload)
	assert uploaded.status_code == 303
	assert store.app_by_uid('app1')!.env.trim_space() == 'UPLOADED=yes'
}

fn test_environment_rejects_invalid_lines() {
	mut store := seeded_app_store('stopped')
	mut server := new(auth.new(store, 1), store, false)
	resp := server.handle(post_request('/apps/app1/environment', 'env=NOEQUALS'))
	assert resp.status_code == 400
	assert resp.body.contains('KEY=value')
	assert store.app_by_uid('app1')!.env == ''
}

fn test_server_letsencrypt_email_saves_and_validates() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	server.auth.register_admin('admin', 'longpassword123')!
	login := server.handle(post_request('/login', 'username=admin&password=longpassword123'))
	token := cookie_value(required_header(login, .set_cookie), auth.session_cookie)!

	page := server.handle(get_request_with_cookie('/server/access', token))
	assert page.status_code == 200
	assert page.body.contains('name="email"')
	assert page.body.contains('LetsEncrypt email')

	saved := server.handle(post_request_with_cookie('/server/letsencrypt-email',
		'email=admin%40example.org', token))
	assert saved.status_code == 303
	assert required_header(saved, .location) == '/server/access'
	assert store.get_setting('letsencrypt_email')! == 'admin@example.org'

	shown := server.handle(get_request_with_cookie('/server/access', token))
	assert shown.body.contains('value="admin@example.org"')

	invalid := server.handle(post_request_with_cookie('/server/letsencrypt-email',
		'email=not-an-email', token))
	assert invalid.status_code == 400
	assert invalid.body.contains('valid email')
	assert store.get_setting('letsencrypt_email')! == 'admin@example.org'
}

fn test_server_entrypoints_add_list_and_delete() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	server.auth.register_admin('admin', 'longpassword123')!
	login := server.handle(post_request('/login', 'username=admin&password=longpassword123'))
	token := cookie_value(required_header(login, .set_cookie), auth.session_cookie)!

	reserved := server.handle(post_request_with_cookie('/server/entrypoints',
		'name=web&port=8080&protocol=tcp', token))
	assert reserved.status_code == 400
	assert reserved.body.contains('built in')

	saved := server.handle(post_request_with_cookie('/server/entrypoints',
		'name=dns-udp&port=5353&protocol=udp', token))
	assert saved.status_code == 303
	entrypoints := store.traefik_entrypoints()!
	assert entrypoints.len == 1
	assert entrypoints[0].name == 'dns-udp'
	assert entrypoints[0].address == ':5353/udp'

	conflict := server.handle(post_request_with_cookie('/server/entrypoints',
		'name=dns-udp2&port=5353&protocol=udp', token))
	assert conflict.status_code == 400
	assert conflict.body.contains('already listens')

	page := server.handle(get_request_with_cookie('/server/routing', token))
	assert page.status_code == 200
	assert page.body.contains('<td>dns-udp</td>')
	assert page.body.contains('<td>:5353/udp</td>')

	deleted := server.handle(post_request_with_cookie('/server/entrypoints/delete',
		'name=dns-udp', token))
	assert deleted.status_code == 303
	assert store.traefik_entrypoints()!.len == 0
}

fn test_metrics_pages_and_live_fragments() {
	mut store := new_test_store()
	app_uid := 'abcdefghijklmnopqrstuvwx12'
	svc_uid := 'abcdefghijklmnopqrstuvwx34'
	store.app_data = [
		db.AppSummary{
			uid:        app_uid
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	store.service_data[app_uid] = [
		db.Service{
			uid:           svc_uid
			app_uid:       app_uid
			name:          'web'
			image:         'nginx'
			desired_state: 'running'
		},
	]
	hist_now := time.now().unix()
	store.resource_data = [
		db.ResourceSample{ scope: 'system', ts: hist_now - 120, cpu_milli: 25000, mem_bytes: 536870912, resolution: 'raw' },
		db.ResourceSample{ scope: 'system', ts: hist_now - 60, cpu_milli: 50000, mem_bytes: 1073741824, resolution: 'raw' },
		db.ResourceSample{ scope: app_uid, ts: hist_now - 60, cpu_milli: 15000, mem_bytes: 167772160, resolution: 'raw' },
		db.ResourceSample{ scope: 'svc:${svc_uid}', ts: hist_now - 60, cpu_milli: 15000, mem_bytes: 167772160, resolution: 'raw' },
		db.ResourceSample{ scope: 'ctr:cairn-traefik', ts: hist_now - 60, cpu_milli: 99000, mem_bytes: 536870912, resolution: 'raw' },
		db.ResourceSample{ scope: 'ctr:portainer', ts: hist_now - 60, cpu_milli: 5000, mem_bytes: 67108864, resolution: 'raw' },
	]
	mut server := new(auth.new(store, 1), store, false)
	server.set_container_stats_fn(fn () ![]containerd.ContainerStats {
		return [
			containerd.ContainerStats{
				name:        'cairn-abcdefghijklmnopqrstuvwx12-web-1'
				cpu_percent: '12.5%'
				mem_usage:   '128MiB / 1GiB'
			},
			containerd.ContainerStats{
				name:        'cairn-abcdefghijklmnopqrstuvwx34-dep1'
				cpu_percent: '2.5%'
				mem_usage:   '32MiB / 1GiB'
			},
			containerd.ContainerStats{
				name:        'cairn-traefik'
				cpu_percent: '99.0%'
				mem_usage:   '512MiB / 1GiB'
			},
			containerd.ContainerStats{
				name:        'portainer'
				cpu_percent: '5.0%'
				mem_usage:   '64MiB / 1GiB'
			},
		]
	})

	overview := server.handle(get_request('/metrics'))
	assert overview.status_code == 200
	assert overview.body.contains('href="/metrics" aria-current="page"')
	assert overview.body.contains('data-live-url="/metrics/live"')
	assert overview.body.contains('href="/metrics/resources"')
	assert overview.body.contains('>Network Usage</span>')
	assert overview.body.contains('>Disk Usage</span>')
	assert overview.body.contains('CPU usage')
	assert overview.body.contains('cores')

	live := server.handle(get_request('/metrics/live'))
	assert live.status_code == 200
	assert live.body.contains('CPU usage')
	assert !live.body.contains('<h1>Metrics</h1>')

	resources := server.handle(get_request('/metrics/resources'))
	assert resources.status_code == 200
	assert resources.body.contains('<td>System (host only)</td>')
	assert resources.body.contains('resources-table')
	assert resources.body.contains('<td>demo</td>')
	assert resources.body.contains('<td>15.0%</td>')
	assert resources.body.contains('<td>160.0 MiB</td>')
	assert resources.body.contains('<td>Unmanaged</td>')
	assert resources.body.contains('<td>Cairn</td>')
	assert resources.body.contains('<td>cairn-traefik</td>')
	assert resources.body.contains('<td>99.0%</td>')
	assert resources.body.contains('<td>5.0%</td>')
	assert resources.body.contains('<td>64.0 MiB</td>')
	assert resources.body.contains('network-services')
	assert resources.body.contains('<td>web</td>')
	assert resources.body.contains('<td>portainer</td>')
	assert resources.body.contains('href="/metrics/resources?range=24h"')
	assert resources.body.contains('>CPU</text>')
	assert resources.body.contains('>Memory</text>')
	assert resources.body.contains('>50%</text>')
	assert !resources.body.contains('GPU')

	resources_live := server.handle(get_request('/metrics/resources/live'))
	assert resources_live.status_code == 200
	assert resources_live.body.contains('<td>demo</td>')
	assert !resources_live.body.contains('<h1>')
}

fn test_metrics_requires_login() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/metrics'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
}

fn test_metrics_network_page_totals_graphs_and_live() {
	mut store := seeded_app_store('stopped')
	now := time.now().unix()
	store.network_data = [
		db.NetworkSample{ scope: 'system', ts: now - 120, rx_delta: 120000, tx_delta: 60000, resolution: 'raw' },
		db.NetworkSample{ scope: 'system', ts: now - 60, rx_delta: 60000, tx_delta: 30000, resolution: 'raw' },
		db.NetworkSample{ scope: 'app1', ts: now - 120, rx_delta: 60000, tx_delta: 30000, resolution: 'raw' },
		db.NetworkSample{ scope: 'app1', ts: now - 60, rx_delta: 60000, tx_delta: 30000, resolution: 'raw' },
		db.NetworkSample{ scope: 'unmanaged', ts: now - 60, rx_delta: 6000, tx_delta: 3000, resolution: 'raw' },
		db.NetworkSample{ scope: 'cairn', ts: now - 60, rx_delta: 12000, tx_delta: 6000, resolution: 'raw' },
		db.NetworkSample{ scope: 'ctr:cairn-traefik', ts: now - 60, rx_delta: 12000, tx_delta: 6000, resolution: 'raw' },
	]
	mut server := new(auth.new(store, 1), store, false)
	page := server.handle(get_request('/metrics/network'))
	assert page.status_code == 200
	assert page.body.contains('>Network Usage</span>')
	assert page.body.contains('>Last day</a>')
	assert page.body.contains('>All time</a>')
	assert page.body.contains('<polyline')
	assert page.body.contains('Toggle service details')
	assert page.body.contains('Toggle graph')
	assert page.body.contains('>Download</text>')
	assert page.body.contains('viewBox="0 0 640 240"')
	assert !page.body.contains('preserveAspectRatio="none"')
	assert page.body.contains('stat-card')
	assert page.body.contains('stat-grid')
	assert page.body.contains('<td>demo</td>')
	assert page.body.contains('<td>117.2 KiB</td>')
	assert page.body.contains('<td>Unmanaged</td>')
	assert page.body.contains('<td>Cairn</td>')
	assert page.body.contains('1000 B/s')

	live := server.handle(get_request('/metrics/network/live?range=7d'))
	assert live.status_code == 200
	assert live.body.contains('<polyline')
	assert live.body.contains('<td>demo</td>')
	assert !live.body.contains('<h1>')
}

fn test_metrics_resources_resolves_truncated_stats_names() {
	mut store := seeded_app_store('running')
	mut server := new(auth.new(store, 1), store, false)
	server.set_container_lister(fn () ![]containerd.Container {
		return [
			containerd.Container{ id: 'abc123def4567890', name: 'cairn-app1-web-1' },
			containerd.Container{ id: 'def456abc1237890', name: 'cairn-traefik' },
		]
	})
	server.set_container_stats_fn(fn () ![]containerd.ContainerStats {
		return [
			containerd.ContainerStats{
				id:          'abc123'
				name:        'cairn-app1'
				cpu_percent: '10.0%'
				mem_usage:   '100MiB / 1GiB'
			},
			containerd.ContainerStats{
				id:          'def456'
				name:        'cairn-traefi'
				cpu_percent: '50.0%'
				mem_usage:   '900MiB / 1GiB'
			},
		]
	})
	page := server.handle(get_request('/metrics/resources'))
	assert page.status_code == 200
	assert page.body.contains('<td>demo</td>')
	assert page.body.contains('<td>10.0%</td>')
	assert page.body.contains('<td>100.0 MiB</td>')
	assert !page.body.contains('cairn-traefi -')
}

fn test_metrics_resources_prefers_cgroup_usage() {
	mut store := seeded_app_store('running')
	mut server := new(auth.new(store, 1), store, false)
	server.set_container_stats_fn(fn () ![]containerd.ContainerStats {
		return [
			containerd.ContainerStats{
				id:          'abc123'
				name:        'cairn-app1-web-1'
				cpu_percent: '99.0%'
				mem_usage:   '900MiB / 1GiB'
			},
		]
	})
	server.set_cgroup_usage_fn(fn () !containerd.CgroupUsage {
		return containerd.CgroupUsage{
			cpu_percent:     100.0
			mem_working_set: 1073741824
			available:       true
			mem_available:   true
			cpu_available:   true
			containers:      [
				containerd.ContainerUsage{
					name:            'cairn-app1-web-1'
					cpu_percent:     20.0
					mem_working_set: 209715200
				},
				containerd.ContainerUsage{
					name:            'cairn-traefik'
					cpu_percent:     5.0
					mem_working_set: 52428800
				},
			]
		}
	})
	page := server.handle(get_request('/metrics/resources'))
	assert page.status_code == 200
	assert page.body.contains('<td>75.0%</td>')
	assert page.body.contains('<td>774.0 MiB</td>')
	assert page.body.contains('<td>20.0%</td>')
	assert page.body.contains('<td>200.0 MiB</td>')
	assert !page.body.contains('<td>99.0%</td>')
}

fn test_metrics_resources_partial_cgroup_uses_container_values() {
	mut store := seeded_app_store('running')
	mut server := new(auth.new(store, 1), store, false)
	server.set_container_stats_fn(fn () ![]containerd.ContainerStats {
		return [
			containerd.ContainerStats{
				id:          'abc123'
				name:        'cairn-app1-web-1'
				cpu_percent: '99.0%'
				mem_usage:   '900MiB / 1GiB'
			},
		]
	})
	server.set_cgroup_usage_fn(fn () !containerd.CgroupUsage {
		return containerd.CgroupUsage{
			available:  true
			containers: [
				containerd.ContainerUsage{
					name:            'cairn-app1-web-1'
					cpu_percent:     20.0
					mem_working_set: 209715200
				},
			]
		}
	})
	page := server.handle(get_request('/metrics/resources'))
	assert page.status_code == 200
	assert page.body.contains('<td>20.0%</td>')
	assert page.body.contains('<td>200.0 MiB</td>')
	assert !page.body.contains('<td>99.0%</td>')
}

fn test_disk_pages_render_usage_and_storage() {
	mut store := seeded_app_store('running')
	disk_now := time.now().unix()
	store.disk_data = [
		db.DiskSample{ scope: 'app1', ts: disk_now - 3600, rootfs_bytes: 104857600, writable_bytes: 5242880, mounts_bytes: 52428800, resolution: 'raw' },
		db.DiskSample{ scope: 'app1', ts: disk_now - 60, rootfs_bytes: 104857600, writable_bytes: 10485760, mounts_bytes: 52428800, resolution: 'raw' },
		db.DiskSample{ scope: 'svc:svc1', ts: disk_now - 60, rootfs_bytes: 104857600, writable_bytes: 10485760, mounts_bytes: 52428800, resolution: 'raw' },
	]
	mut server := new(auth.new(store, 1), store, false)
	server.set_disk_usage_fn(fn () !containerd.DiskUsage {
		return containerd.DiskUsage{
			available:  true
			containers: [
				containerd.ContainerDiskUsage{
					name:           'cairn-app1-web-1'
					id:             'abc123'
					rootfs_bytes:   104857600
					writable_bytes: 10485760
					writable_known: true
					mounts:         [
						containerd.MountUsage{ source: '/host/data', destination: '/data', typ: 'bind', size_bytes: 52428800 },
					]
				},
				containerd.ContainerDiskUsage{ name: 'cairn-traefik', id: 'def456', rootfs_bytes: 20971520 },
			]
			images:     [
				containerd.ImageUsage{ id: 'i1', name: 'nginx:alpine', size_bytes: 209715200 },
			]
		}
	})
	disk := server.handle(get_request('/metrics/disk'))
	assert disk.status_code == 200
	assert disk.body.contains('href="/metrics/disk"')
	assert disk.body.contains('>Disk Usage</span>')
	assert disk.body.contains('<td>demo</td>')
	assert disk.body.contains('<td>100.0 MiB</td>')
	assert disk.body.contains('<td>10.0 MiB</td>')
	assert disk.body.contains('<td>50.0 MiB</td>')
	assert disk.body.contains('<td>150.0 MiB</td>')
	assert disk.body.contains('<td>Cairn</td>')
	assert disk.body.contains('/data')
	assert disk.body.contains('href="/metrics/disk?range=24h"')
	assert disk.body.contains('>Total</text>')
	assert disk.body.contains('>Writable</text>')

	storage := server.handle(get_request('/apps/app1/storage'))
	assert storage.status_code == 200
	assert storage.body.contains('href="/apps/app1/storage"')
	assert storage.body.contains('>Storage</span>')
	assert storage.body.contains('<td>demo</td>')
	assert storage.body.contains('/host/data')
	assert storage.body.contains('href="/apps/app1/storage?range=24h"')
}

fn test_metrics_cgroup_sample_is_cached_for_two_seconds() {
	mut store := seeded_app_store('running')
	mut server := new(auth.new(store, 1), store, false)
	cgroup_with_cpu := fn (cpu f64) fn () !containerd.CgroupUsage {
		return fn [cpu] () !containerd.CgroupUsage {
			return containerd.CgroupUsage{
				available:  true
				containers: [
					containerd.ContainerUsage{
						name:            'cairn-app1-web-1'
						cpu_percent:     cpu
						mem_working_set: 209715200
					},
				]
			}
		}
	}
	server.set_cgroup_usage_fn(cgroup_with_cpu(20.0))
	first := server.handle(get_request('/metrics/resources'))
	assert first.status_code == 200
	assert first.body.contains('<td>20.0%</td>')
	server.set_cgroup_usage_fn(cgroup_with_cpu(33.0))
	second := server.handle(get_request('/metrics/resources'))
	assert second.status_code == 200
	// Within the 2s cache window the first sample is reused.
	assert second.body.contains('<td>20.0%</td>')
	assert !second.body.contains('<td>33.0%</td>')
}

fn test_server_page_compact_forms() {
	mut store := new_test_store()
	store.entrypoint_data['dns-udp'] = ':53/udp'
	mut server := new(auth.new(store, 1), store, false)

	overview := server.handle(get_request('/server'))
	assert overview.status_code == 200
	assert overview.body.contains('data-live-url="/server/live"')
	assert overview.body.contains('Cairn updates')
	assert overview.body.contains('class="app-sidebar"')

	access := server.handle(get_request('/server/access'))
	assert access.status_code == 200
	assert access.body.contains('LetsEncrypt')
	assert access.body.contains('Serve through Traefik')

	routing := server.handle(get_request('/server/routing'))
	assert routing.status_code == 200
	assert routing.body.contains('class="entrypoint-form"')
	assert routing.body.contains('compact-button')
}

fn test_format_load_time_units() {
	assert format_load_time(-5) == '0 ns'
	assert format_load_time(0) == '0 ns'
	assert format_load_time(999) == '999 ns'
	assert format_load_time(1500000) == '1.50 ms'
	assert format_load_time(2500000000) == '2.50 s'
	assert format_load_time(90000000000) == '1m 30.0s'
	assert cairn_version_label() == 'v${updater.cairn_version}'
}

fn test_footer_shows_brand_load_time_and_version_on_pages() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), false)
	page := server.handle(get_request('/'))
	assert page.status_code == 200
	assert page.body.contains('class="site-footer"')
	assert page.body.contains('<span class="footer-brand">Cairn</span>')
	assert page.body.contains('data-load-time')
	assert !page.body.contains('{{load_time}}')
	assert page.body.contains('v${updater.cairn_version}')
	assert (page.header.get(.content_length) or { '' }) == page.body.len.str()
}

fn test_api_token_management_and_deploy() {
	mut store := new_test_store()
	store.app_data = [
		db.AppSummary{
			uid:        'app1'
			name:       'demo'
			created_at: '2026'
			updated_at: '2026'
		},
	]
	store.service_data['app1'] = [
		db.Service{
			uid:           'svc1'
			app_uid:       'app1'
			name:          'web'
			image:         'nginx'
			desired_state: 'stopped'
		},
	]
	mut server := new(auth.new(store, 1), store, false)
	page := server.handle(get_request('/api'))
	assert page.status_code == 200
	assert page.body.contains('href="/api" aria-current="page"')
	assert page.body.contains('No tokens yet.')
	assert page.body.contains('name="resource-deploy"')

	created := server.handle(post_request('/api/tokens', 'name=ci&resource-deploy=1'))
	assert created.status_code == 200
	assert created.body.contains('Show token')
	idx := created.body.index('cairn_') or { -1 }
	assert idx >= 0
	token := created.body[idx..].all_before('<')
	assert token.len > 6
	tokens := store.api_tokens()!
	assert tokens.len == 1
	assert tokens[0].has_permission('resource-deploy')
	// Permission chips summarize the row; editing happens in the expanded row.
	list := server.handle(get_request('/api'))
	assert list.body.contains('permission-chip')
	assert list.body.contains('service-edit-row')
	assert list.body.contains('<td colspan="5">')
	token_uid := tokens[0].uid

	unauthorized := server.handle(post_request('/api/deploy', 'service_uid=svc1'))
	assert unauthorized.status_code == 401
	assert unauthorized.body.contains('missing bearer token')

	mut req := post_request('/api/deploy', 'app=demo&service=web')
	req.header.add(.authorization, 'Bearer ${token}')
	resp := server.handle(req)
	assert resp.status_code == 202
	assert resp.body.contains('"status":"queued"')
	deployments := store.deployments('app1')!
	assert deployments.len == 1
	assert deployments[0].action == .deploy
	assert store.services('app1')![0].desired_state == 'running'

	mut repull_req := post_request('/api/deploy', 'service_uid=svc1&repull=true')
	repull_req.header.add(.authorization, 'Bearer ${token}')
	repull := server.handle(repull_req)
	assert repull.status_code == 202
	assert repull.body.contains('"action":"update"')
	assert repull.body.contains('"repull":true')

	mut json_req := post_request('/api/deploy', '{"service_uid":"svc1","repull":true}')
	json_req.header.add(.content_type, 'application/json')
	json_req.header.add(.authorization, 'Bearer ${token}')
	json_resp := server.handle(json_req)
	assert json_resp.status_code == 202
	assert json_resp.body.contains('"action":"update"')

	server.handle(post_request('/api/tokens/${token_uid}/permissions', ''))
	assert store.api_tokens()![0].permission_list().len == 0
	mut denied_req := post_request('/api/deploy', 'service_uid=svc1')
	denied_req.header.add(.authorization, 'Bearer ${token}')
	denied := server.handle(denied_req)
	assert denied.status_code == 403

	mut bad_req := post_request('/api/deploy', 'service_uid=svc1')
	bad_req.header.add(.authorization, 'Bearer cairn_nope')
	assert server.handle(bad_req).status_code == 401

	unknown := server.handle(post_request('/api/deploy', 'app=demo&service=missing'))
	assert unknown.status_code == 401

	server.handle(post_request('/api/tokens/${token_uid}/delete', ''))
	assert store.api_tokens()!.len == 0
}

fn test_api_page_requires_login() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(get_request('/api'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
}

fn test_traefik_expose_settings() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	resp := server.handle(post_request('/server/traefik-expose', 'enabled=1&url=cairn.test'))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'

	// Auth is on, so drive the handler directly with a signed-in user.
	user := db.User{
		uid:      'user1'
		username: 'admin'
		is_admin: true
	}
	missing_host := server.set_traefik_expose(post_request('/server/traefik-expose',
		'enabled=1&url=not a host'), user)
	assert missing_host.status_code == 400
	assert missing_host.body.contains('must be a host')

	https_without_email := server.set_traefik_expose(post_request('/server/traefik-expose',
		'enabled=1&url=cairn.test&https=1'), user)
	assert https_without_email.status_code == 400
	assert https_without_email.body.contains('HTTPS requires a LetsEncrypt email')

	store.settings_data['letsencrypt_email'] = 'admin@example.org'
	saved := server.set_traefik_expose(post_request('/server/traefik-expose',
		'enabled=1&url=cairn.test&https=1'), user)
	assert saved.status_code == 303
	assert store.settings_data['cairn_traefik_enabled'] == '1'
	assert store.settings_data['cairn_traefik_url'] == 'cairn.test'
	assert store.settings_data['cairn_traefik_https'] == '1'

	page := server.server_access_response(.ok, '', '', user)
	assert page.status_code == 200
	assert page.body.contains('Serve through Traefik')
	assert page.body.contains('action="/server/traefik-expose"')
	assert page.body.contains('value="cairn.test"')
	assert page.body.contains('name="https" value="1" checked')

	disabled := server.set_traefik_expose(post_request('/server/traefik-expose', ''), user)
	assert disabled.status_code == 303
	assert store.settings_data['cairn_traefik_enabled'] == '0'
	assert store.settings_data['cairn_traefik_https'] == '0'
}

fn test_registry_auth_settings() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1), store, true)
	user := db.User{
		uid:      'user1'
		username: 'admin'
		is_admin: true
	}

	page := server.server_registry_response(.ok, '', user)
	assert page.status_code == 200
	assert page.body.contains('GitHub Container Registry')
	assert page.body.contains('Status: not configured')

	saved := server.set_registry_auth(post_request('/server/registry-auth',
		'username=octocat&token=ghp_secret'), user)
	assert saved.status_code == 303
	assert store.get_setting('github_registry_username')! == 'octocat'
	assert store.get_setting('github_registry_token')! == 'ghp_secret'

	updated := server.server_registry_response(.ok, '', user)
	assert updated.body.contains('Status: configured')
	assert updated.body.contains('value="octocat"')
	assert !updated.body.contains('ghp_secret')

	cleared := server.set_registry_auth(post_request('/server/registry-auth', 'username=&token='),
		user)
	assert cleared.status_code == 303
	assert store.get_setting('github_registry_username')! == ''
	assert store.get_setting('github_registry_token')! == ''
}

fn test_env_set_and_delete() {
	content := '# top\nA=1\nB=2\nA=3\n'
	assert env_set(content, 'A', '9') == '# top\nA=9\nB=2\n'
	assert env_set(content, 'C', '4') == '# top\nA=1\nB=2\nA=3\nC=4\n'
	assert env_delete(content, 'A') == '# top\nB=2\n'
	assert env_delete('A=1', 'A') == ''
	assert env_set('', 'A', '1') == 'A=1\n'
	assert env_entry_key('export FOO=bar') == 'FOO'
	assert env_entry_key('# FOO=bar') == ''
	assert env_entry_key('garbage') == ''
}

fn test_environment_variable_editing() {
	mut store := seeded_app_store('stopped')
	store.env_data['app1'] = '# top\nFOO=old\nDUP=1\nDUP=2\n'
	mut server := new(auth.new(store, 1), store, false)

	page := server.handle(get_request('/apps/app1/environment'))
	assert page.status_code == 200
	assert page.body.contains('action="/apps/app1/environment/variable"')
	assert page.body.contains('type="password" name="value" value="old"')

	saved := server.handle(post_request('/apps/app1/environment/variable',
		'key=FOO&value=new&action=save'))
	assert saved.status_code == 303
	assert required_header(saved, .location) == '/apps/app1/environment'
	assert store.app_by_uid('app1')!.env == '# top\nFOO=new\nDUP=1\nDUP=2\n'

	added := server.handle(post_request('/apps/app1/environment/variable',
		'key=NEW_VAR&value=v&action=save'))
	assert added.status_code == 303
	assert store.app_by_uid('app1')!.env.contains('NEW_VAR=v')

	deleted := server.handle(post_request('/apps/app1/environment/variable',
		'key=DUP&action=delete'))
	assert deleted.status_code == 303
	assert !store.app_by_uid('app1')!.env.contains('DUP')

	invalid := server.handle(post_request('/apps/app1/environment/variable',
		'key=1BAD&value=x&action=save'))
	assert invalid.status_code == 400
	assert invalid.body.contains('Variable name must use')

	multiline := server.handle(post_request('/apps/app1/environment/variable',
		'key=FOO&value=a%0Ab&action=save'))
	assert multiline.status_code == 400
	assert multiline.body.contains('single line')
	assert store.app_by_uid('app1')!.env == '# top\nFOO=new\nNEW_VAR=v\n'
}

fn test_write_routes_require_login() {
	mut server := new(auth.new(new_test_store(), 1), new_test_store(), true)
	resp := server.handle(post_request('/apps', 'name=demo&compose='))
	assert resp.status_code == 303
	assert required_header(resp, .location) == '/login'
}

fn get_request(path string) http.Request {
	return http.Request{
		url: path
	}
}

fn get_request_with_cookie(path string, token string) http.Request {
	mut req := get_request(path)
	req.add_cookie(http.Cookie{
		name:  auth.session_cookie
		value: token
	})
	return req
}

fn post_request(path string, body string) http.Request {
	return http.Request{
		method: .post
		url:    path
		data:   body
	}
}

fn post_request_with_cookie(path string, body string, token string) http.Request {
	mut req := post_request(path, body)
	req.add_cookie(http.Cookie{
		name:  auth.session_cookie
		value: token
	})
	return req
}

fn cookie_value(header string, name string) !string {
	pair := header.all_before(';')
	parts := pair.split_nth('=', 2)
	if parts.len != 2 || parts[0] != name {
		return error('cookie ${name} not found')
	}
	return parts[1]
}

fn required_header(resp http.Response, key http.CommonHeader) string {
	return resp.header.get(key) or { panic('missing response header') }
}
