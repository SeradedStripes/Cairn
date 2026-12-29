module web

import auth
import containerd
import db
import net.http
import proxy
import time
import updater

const recent_deployment_limit = 50

pub struct Server {
mut:
	auth               auth.Auth
	store              Store
	auth_enabled       bool
	update_manager     updater.ServerUpdateManager
	traefik_sync       updater.TraefikSyncConfig
	containers_fn      fn () ![]containerd.Container = no_containers
	containers_enabled bool
	stats_fn           fn () ![]containerd.ContainerStats = no_stats
	stats_enabled      bool
	cgroup_fn          fn () !containerd.CgroupUsage = no_cgroup
	cgroup_enabled     bool
	disk_fn            fn () !containerd.DiskUsage = no_disk
	disk_enabled       bool
	disk_cache         containerd.DiskUsage
	disk_cache_unix    i64
	cgroup_cache       containerd.CgroupUsage
	cgroup_cache_nano  i64
	started_at         time.Time
	start_cpu_ticks    u64
}

pub fn new(auth_service auth.Auth, store Store, auth_enabled bool) Server {
	return new_with_update_manager(auth_service, store, auth_enabled, updater.ServerUpdateManager{})
}

pub fn new_with_update_manager(auth_service auth.Auth, store Store, auth_enabled bool, update_manager updater.ServerUpdateManager) Server {
	return new_with_traefik_sync(auth_service, store, auth_enabled, update_manager,
		updater.TraefikSyncConfig{})
}

pub fn new_with_traefik_sync(auth_service auth.Auth, store Store, auth_enabled bool, update_manager updater.ServerUpdateManager, traefik_sync updater.TraefikSyncConfig) Server {
	return Server{
		auth:            auth_service
		store:           store
		auth_enabled:    auth_enabled
		update_manager:  update_manager
		traefik_sync:    traefik_sync
		started_at:      time.now()
		start_cpu_ticks: process_cpu_ticks() or { 0 }
	}
}

pub fn run(addr string, auth_service auth.Auth, store Store, auth_enabled bool) {
	run_with_update_manager(addr, auth_service, store, auth_enabled, updater.ServerUpdateManager{})
}

pub fn run_with_traefik_sync(addr string, auth_service auth.Auth, store Store, auth_enabled bool, update_manager updater.ServerUpdateManager, traefik_sync updater.TraefikSyncConfig) {
	run_with_runtime(addr, auth_service, store, auth_enabled, update_manager, traefik_sync,
		no_containers, false, no_stats, false, no_cgroup, false, no_disk, false)
}

pub fn run_with_runtime(addr string, auth_service auth.Auth, store Store, auth_enabled bool, update_manager updater.ServerUpdateManager, traefik_sync updater.TraefikSyncConfig, containers_fn fn () ![]containerd.Container, containers_enabled bool, stats_fn fn () ![]containerd.ContainerStats, stats_enabled bool, cgroup_fn fn () !containerd.CgroupUsage, cgroup_enabled bool, disk_fn fn () !containerd.DiskUsage, disk_enabled bool) {
	mut handler := new_with_traefik_sync(auth_service, store, auth_enabled, update_manager,
		traefik_sync)
	if containers_enabled {
		handler.set_container_lister(containers_fn)
	}
	if stats_enabled {
		handler.set_container_stats_fn(stats_fn)
	}
	if cgroup_enabled {
		handler.set_cgroup_usage_fn(cgroup_fn)
	}
	if disk_enabled {
		handler.set_disk_usage_fn(disk_fn)
	}
	mut server := http.Server{}
	server.addr = addr
	server.handler = handler
	server.listen_and_serve()
}

pub fn run_with_update_manager(addr string, auth_service auth.Auth, store Store, auth_enabled bool, update_manager updater.ServerUpdateManager) {
	run_with_traefik_sync(addr, auth_service, store, auth_enabled, update_manager,
		updater.TraefikSyncConfig{})
}

pub fn (mut s Server) handle(req http.Request) http.Response {
	started := time.now().unix_nano()
	path := req.url.all_before('?')
	if s.auth_enabled && !is_public_path(path) {
		user := s.current_user(req) or { return finish_response(redirect('/login'), started) }
		return finish_response(s.route(req, path, user), started)
	}
	return finish_response(s.route(req, path, db.User{}), started)
}

// finish_response stamps the server-side load time into the footer.
// new_response sets Content-Length from the unstamped body, so refresh it.
fn finish_response(resp http.Response, started i64) http.Response {
	mut stamped := resp
	stamped.body = stamped.body.replace('{{load_time}}', format_load_time(time.now().unix_nano() - started))
	stamped.header.set(.content_length, stamped.body.len.str())
	return stamped
}

fn (mut s Server) route(req http.Request, path string, user db.User) http.Response {
	match req.method {
		.get {
			match path {
				'/' {
					return s.index(user)
				}
				'/login' {
					return s.login_page(req)
				}
				'/setup' {
					return s.setup_page(req)
				}
				'/deployments' {
					return s.deployments_page(user)
				}
				'/server' {
					return s.server_page(user)
				}
				'/server/access' {
					return s.server_access_response(.ok, '', '', user)
				}
				'/server/registry' {
					return s.server_registry_response(.ok, '', user)
				}
				'/server/routing' {
					return s.server_routing_response(.ok, '', user)
				}
				'/api' {
					return s.api_page(user, '', '')
				}
				'/metrics' {
					return s.metrics_page(user)
				}
				'/metrics/live' {
					return s.metrics_live()
				}
				'/metrics/resources' {
					return s.metrics_resources_page(req, user)
				}
				'/metrics/resources/live' {
					return s.metrics_resources_live(req)
				}
				'/metrics/network' {
					return s.metrics_network_page(req, user)
				}
				'/metrics/network/live' {
					return s.metrics_network_live(req)
				}
				'/metrics/disk' {
					return s.metrics_disk_page(req, user)
				}
				'/server/live' {
					return s.server_live()
				}
				'/profile' {
					return s.profile_page(user)
				}
				'/apps/new' {
					return s.new_app_page(user)
				}
				'/style.css' {
					return stylesheet_response()
				}
				'/live.js' {
					return live_script_response()
				}
				'/new-app.js' {
					return new_app_script_response()
				}
				'/sidebar.js' {
					return sidebar_script_response()
				}
				else {
					if path.starts_with('/apps/') {
						rest := path.all_after('/apps/')
						parts := rest.split('/')
						if parts.len == 1 {
							return s.app_page(parts[0], user)
						}
						if parts.len == 2 && parts[1] == 'settings' {
							return s.settings_page(parts[0], user)
						}
						if parts.len == 2 && parts[1] == 'environment' {
							return s.environment_page(parts[0], user)
						}
						if parts.len == 2 && parts[1] == 'deployments' {
							return s.app_deployments_page(parts[0], user)
						}
						if parts.len == 2 && parts[1] == 'storage' {
							return s.app_storage_page(req, parts[0], user)
						}
						return not_found()
					}
					return not_found()
				}
			}
		}
		.post {
			match path {
				'/login' {
					return s.login(req)
				}
				'/setup' {
					return s.setup(req)
				}
				'/logout' {
					return s.logout(req)
				}
				'/server/letsencrypt-email' {
					return s.set_letsencrypt_email(req, user)
				}
				'/server/registry-auth' {
					return s.set_registry_auth(req, user)
				}
				'/server/entrypoints' {
					return s.add_entrypoint(req, user)
				}
				'/server/entrypoints/delete' {
					return s.delete_entrypoint(req, user)
				}
				'/server/traefik-expose' {
					return s.set_traefik_expose(req, user)
				}
				'/server/check-update' {
					return s.check_server_update()
				}
				'/server/update' {
					return s.update_server()
				}
				'/apps' {
					return s.create_app(req, user)
				}
				'/apps/fetch-compose' {
					return s.fetch_compose_file(req)
				}
				'/api/deploy' {
					return s.api_deploy(req)
				}
				'/api/tokens' {
					return s.create_api_token(req, user)
				}
				else {
					if path.starts_with('/api/tokens/') {
						rest := path.all_after('/api/tokens/')
						parts := rest.split('/')
						if parts.len == 2 && parts[0] != '' && parts[1] == 'permissions' {
							return s.update_api_token_permissions(req, parts[0], user)
						}
						if parts.len == 2 && parts[0] != '' && parts[1] == 'delete' {
							return s.delete_api_token(parts[0])
						}
						return not_found()
					}
					if path.starts_with('/apps/') {
						return s.app_post(req, path.all_after('/apps/'), user)
					}
					return not_found()
				}
			}
		}
		else {
			return text_response(.method_not_allowed, 'method not allowed')
		}
	}
}

fn (mut s Server) index(user db.User) http.Response {
	apps := s.store.app_summaries() or { return internal_error() }
	return html_response(.ok, render_apps(apps, user.username, s.auth_enabled))
}

fn (mut s Server) app_page(uid string, user db.User) http.Response {
	if uid == '' || uid.contains('/') {
		return not_found()
	}
	app := s.store.app_by_uid(uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	services := s.store.services(uid) or { return internal_error() }
	deployments := s.store.deployments(uid) or { return internal_error() }
	return html_response(.ok, render_app(app, services, s.current_states(services, deployments),
		'', user.username, s.auth_enabled))
}

fn (mut s Server) app_deployments_page(uid string, user db.User) http.Response {
	if uid == '' || uid.contains('/') {
		return not_found()
	}
	app := s.store.app_by_uid(uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	services := s.store.services(uid) or { return internal_error() }
	deployments := s.store.deployments(uid) or { return internal_error() }
	return html_response(.ok, render_app_deployments(app, services, deployments,
		user.username, s.auth_enabled))
}

fn (mut s Server) deployments_page(user db.User) http.Response {
	deployments := s.store.recent_deployments(recent_deployment_limit) or {
		return internal_error()
	}
	return html_response(.ok, render_recent_deployments(deployments, user.username, s.auth_enabled))
}

fn (s Server) server_page(user db.User) http.Response {
	return s.server_overview_response(.ok, user)
}

fn (s Server) server_overview_response(status http.Status, user db.User) http.Response {
	info := s.server_info()
	update_status := s.update_manager.status()
	return html_response(status, render_server_overview(info, update_status, user.username,
		s.auth_enabled))
}

fn (s Server) server_access_response(status http.Status, error_message string, expose_error string, user db.User) http.Response {
	email := s.store.get_setting('letsencrypt_email') or { '' }
	mut onion_host := ''
	for identity in s.store.onion_identities() or { []db.OnionIdentity{} } {
		if identity.service_uid == 'self' {
			onion_host = identity.hostname
			break
		}
	}
	expose := TraefikExpose{
		enabled:    (s.store.get_setting('cairn_traefik_enabled') or { '' }) == '1'
		url:        s.store.get_setting('cairn_traefik_url') or { '' }
		https:      (s.store.get_setting('cairn_traefik_https') or { '' }) == '1'
		tor:        (s.store.get_setting('cairn_tor_enabled') or { '' }) == '1'
		onion_host: onion_host
	}
	return html_response(status, render_server_access(email, error_message, expose,
		expose_error, user.username, s.auth_enabled))
}

fn (s Server) server_registry_response(status http.Status, registry_error string, user db.User) http.Response {
	registry := RegistryAuthView{
		username:   s.store.get_setting('github_registry_username') or { '' }
		configured: (s.store.get_setting('github_registry_token') or { '' }) != ''
		error:      registry_error
	}
	return html_response(status, render_server_registry(registry, user.username, s.auth_enabled))
}

fn (s Server) server_routing_response(status http.Status, entrypoint_error string, user db.User) http.Response {
	entrypoints := s.store.traefik_entrypoints() or { []db.TraefikEntrypoint{} }
	return html_response(status, render_server_routing(entrypoints, entrypoint_error,
		user.username, s.auth_enabled))
}

// set_traefik_expose stores how Cairn itself is served through Traefik.
// The direct listen address stays available either way.
fn (mut s Server) set_traefik_expose(req http.Request, user db.User) http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'Traefik exposure requires authentication')
	}
	form := http.parse_form(req.data)
	enabled := form['enabled'] != ''
	serve_url := form['url'].trim_space()
	https := form['https'] != ''
	tor := form['tor'] != ''
	email := s.store.get_setting('letsencrypt_email') or { '' }
	if enabled {
		if !valid_expose_host(serve_url) {
			return s.server_access_response(.bad_request, '',
				'Traefik serve URL must be a host like cairn.example.org.', user)
		}
		if https && email.trim_space() == '' {
			return s.server_access_response(.bad_request, '',
				'HTTPS requires a LetsEncrypt email set on this page.', user)
		}
	}
	if tor {
		s.store.ensure_onion_identity('self') or {
			return s.server_access_response(.internal_server_error, '',
				'Tor onion identity could not be created.', user)
		}
	}
	s.store.set_setting('cairn_traefik_enabled', if enabled { '1' } else { '0' }) or {
		return text_response(.internal_server_error, 'Traefik exposure could not be saved.')
	}
	s.store.set_setting('cairn_traefik_url', serve_url) or {
		return text_response(.internal_server_error, 'Traefik exposure could not be saved.')
	}
	s.store.set_setting('cairn_traefik_https', if https { '1' } else { '0' }) or {
		return text_response(.internal_server_error, 'Traefik exposure could not be saved.')
	}
	s.store.set_setting('cairn_tor_enabled', if tor { '1' } else { '0' }) or {
		return text_response(.internal_server_error, 'Traefik exposure could not be saved.')
	}
	return redirect('/server/access')
}

fn valid_expose_host(value string) bool {
	if value == '' || value.len > 253 {
		return false
	}
	for ch in value {
		if !(ch.is_alnum() || ch == `.` || ch == `-`) {
			return false
		}
	}
	return true
}

fn (mut s Server) set_letsencrypt_email(req http.Request, user db.User) http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'LetsEncrypt email requires authentication')
	}
	form := http.parse_form(req.data)
	email := form['email'].trim_space()
	if email != '' && !valid_email(email) {
		return s.server_access_response(.bad_request, 'Enter a valid email address.', '',
			user)
	}
	s.store.set_setting('letsencrypt_email', email) or {
		eprintln('cairn server: LetsEncrypt email could not be saved: ${err}')
		return text_response(.internal_server_error, 'LetsEncrypt email could not be saved.')
	}
	return redirect('/server/access')
}

fn (mut s Server) set_registry_auth(req http.Request, user db.User) http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'Registry credentials require authentication')
	}
	form := http.parse_form(req.data)
	username := form['username'].trim_space()
	token := form['token']
	if username == '' && token == '' {
		s.store.set_setting('github_registry_username', '') or {
			return text_response(.internal_server_error, 'Registry credentials could not be saved.')
		}
		s.store.set_setting('github_registry_token', '') or {
			return text_response(.internal_server_error, 'Registry credentials could not be saved.')
		}
		if s.update_manager.data_dir != '' {
			containerd.clear_registry_auth(s.update_manager.data_dir)
		}
		return redirect('/server/registry')
	}
	if username == '' {
		return s.server_registry_response(.bad_request, 'GitHub username is required.', user)
	}
	mut effective_token := token
	if effective_token == '' {
		effective_token = s.store.get_setting('github_registry_token') or { '' }
	}
	if effective_token == '' {
		return s.server_registry_response(.bad_request, 'GitHub token is required.', user)
	}
	if username.len > 255 || effective_token.len > 4096 {
		return s.server_registry_response(.bad_request, 'Registry credentials are too long.',
			user)
	}
	s.store.set_setting('github_registry_username', username) or {
		return text_response(.internal_server_error, 'Registry credentials could not be saved.')
	}
	s.store.set_setting('github_registry_token', effective_token) or {
		return text_response(.internal_server_error, 'Registry credentials could not be saved.')
	}
	if s.update_manager.data_dir != '' {
		containerd.save_registry_auth(s.update_manager.data_dir, containerd.RegistryAuth{
			username: username
			token:    effective_token
		}) or {
			return s.server_registry_response(.internal_server_error,
				'Registry credentials were saved but could not be written for runtime use.',
				user)
		}
	}
	return redirect('/server/registry')
}

fn (mut s Server) add_entrypoint(req http.Request, user db.User) http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'Entrypoints require authentication')
	}
	form := http.parse_form(req.data)
	name := form['name'].trim_space()
	port_text := form['port'].trim_space()
	protocol := form['protocol'].trim_space().to_lower()
	if !valid_entrypoint_name(name) {
		return s.server_routing_response(.bad_request,
			'Entrypoint name must use letters, digits, dash, or underscore.', user)
	}
	if name == 'web' || name == 'websecure' {
		return s.server_routing_response(.bad_request,
			'The web and websecure entrypoints are built in.', user)
	}
	port := port_text.int()
	if port_text != port.str() || port < 1 || port > 65535 {
		return s.server_routing_response(.bad_request,
			'Entrypoint port must be between 1 and 65535.', user)
	}
	if protocol !in ['tcp', 'udp'] {
		return s.server_routing_response(.bad_request,
			'Entrypoint protocol must be TCP or UDP.', user)
	}
	address := if protocol == 'udp' { ':${port}/udp' } else { ':${port}' }
	if s.entrypoint_conflicts(name, protocol, port) {
		return s.server_routing_response(.bad_request,
			'Another entrypoint already listens on ${protocol}:${port}.', user)
	}
	s.store.upsert_traefik_entrypoint(name, address) or {
		eprintln('cairn server: entrypoint could not be saved: ${err}')
		return s.server_routing_response(.internal_server_error,
			'Entrypoint could not be saved.', user)
	}
	return redirect('/server/routing')
}

fn (mut s Server) delete_entrypoint(req http.Request, user db.User) http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'Entrypoints require authentication')
	}
	form := http.parse_form(req.data)
	name := form['name'].trim_space()
	if name == 'web' || name == 'websecure' {
		return s.server_routing_response(.bad_request,
			'The web and websecure entrypoints are built in.', user)
	}
	s.store.delete_traefik_entrypoint(name) or {
		eprintln('cairn server: entrypoint could not be deleted: ${err}')
	}
	if s.traefik_sync.enabled {
		removed := proxy.remove_entrypoint(s.traefik_sync.static_path, name) or {
			eprintln('cairn server: entrypoint could not be removed from the static config: ${err}')
			false
		}
		if removed {
			updater.recreate_traefik(s.traefik_sync) or {
				eprintln('cairn server: Traefik recreate failed: ${err}')
			}
		}
	}
	return redirect('/server/routing')
}

fn (s Server) entrypoint_conflicts(name string, protocol string, port int) bool {
	mut addresses := map[string]string{}
	if s.traefik_sync.enabled && s.traefik_sync.static_path != '' {
		addresses = proxy.static_entrypoint_addresses(s.traefik_sync.static_path) or {
			map[string]string{}
		}
	}
	for _, entrypoint in s.store.traefik_entrypoints() or { []db.TraefikEntrypoint{} } {
		addresses[entrypoint.name] = entrypoint.address
	}
	for other_name, address in addresses {
		if other_name == name {
			continue
		}
		other_protocol, other_port := listen_parts_for_conflict(address)
		if other_protocol == protocol && other_port == port {
			return true
		}
	}
	return false
}

fn listen_parts_for_conflict(address string) (string, int) {
	mut rest := address.trim_space()
	mut protocol := 'tcp'
	if rest.ends_with('/udp') {
		protocol = 'udp'
		rest = rest[..rest.len - 4]
	} else if rest.ends_with('/tcp') {
		rest = rest[..rest.len - 4]
	}
	colon := rest.last_index(':') or { -1 }
	if colon < 0 {
		return protocol, 0
	}
	return protocol, rest[colon + 1..].int()
}

fn valid_entrypoint_name(value string) bool {
	if value == '' || value.len > 64 {
		return false
	}
	for ch in value {
		if !(ch.is_alnum() || ch == `_` || ch == `-`) {
			return false
		}
	}
	return true
}

fn valid_email(value string) bool {
	if value == '' || value.len > 254 || value.contains(' ') || value.contains('\t') {
		return false
	}
	parts := value.split('@')
	if parts.len != 2 {
		return false
	}
	local := parts[0]
	domain := parts[1]
	if local == '' || !domain.contains('.') {
		return false
	}
	for label in domain.split('.') {
		if label == '' || label.starts_with('-') || label.ends_with('-') {
			return false
		}
		for ch in label {
			if !(ch.is_alnum() || ch == `-`) {
				return false
			}
		}
	}
	return true
}

fn (s Server) profile_page(user db.User) http.Response {
	if !s.auth_enabled {
		return redirect('/')
	}
	return html_response(.ok, render_profile(user, user.username, s.auth_enabled))
}

fn (s Server) server_live() http.Response {
	info := s.server_info()
	status := s.update_manager.status()
	return html_response(.ok, render_server_cards(info, status, s.auth_enabled))
}

fn (s Server) check_server_update() http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'server updates require authentication')
	}
	s.update_manager.start_check() or {
		eprintln('cairn server: update check could not start: ${err}')
		return text_response(.internal_server_error, 'Update check could not start: ${err}')
	}
	return redirect('/server')
}

fn (s Server) update_server() http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'server updates require authentication')
	}
	s.update_manager.start_update() or {
		eprintln('cairn server: update could not start: ${err}')
		return text_response(.internal_server_error, 'Update could not start: ${err}')
	}
	return redirect('/server')
}

fn is_public_path(path string) bool {
	return path == '/login' || path == '/setup' || path == '/style.css' || path == '/live.js'
		|| path == '/new-app.js' || path == '/sidebar.js' || path == '/api/deploy'
}

fn stylesheet_response() http.Response {
	mut resp := http.new_response(status: .ok, body: stylesheet)
	resp.header.add(.content_type, 'text/css; charset=utf-8')
	resp.header.add(.cache_control, 'public, max-age=3600')
	return resp
}

fn live_script_response() http.Response {
	mut resp := http.new_response(status: .ok, body: live_script)
	resp.header.add(.content_type, 'text/javascript; charset=utf-8')
	resp.header.add(.cache_control, 'no-cache')
	return resp
}

fn new_app_script_response() http.Response {
	mut resp := http.new_response(status: .ok, body: new_app_script)
	resp.header.add(.content_type, 'text/javascript; charset=utf-8')
	resp.header.add(.cache_control, 'no-cache')
	return resp
}

fn sidebar_script_response() http.Response {
	mut resp := http.new_response(status: .ok, body: sidebar_script)
	resp.header.add(.content_type, 'text/javascript; charset=utf-8')
	resp.header.add(.cache_control, 'no-cache')
	return resp
}

fn compose_response(compose string) http.Response {
	mut resp := http.new_response(status: .ok, body: compose)
	resp.header.add(.content_type, 'text/plain; charset=utf-8')
	resp.header.add(.cache_control, 'no-store')
	resp.header.add(.x_content_type_options, 'nosniff')
	return resp
}

fn html_response(status http.Status, body string) http.Response {
	mut resp := http.new_response(status: status, body: body)
	resp.header.add(.content_type, 'text/html; charset=utf-8')
	resp.header.add(.cache_control, 'no-store')
	resp.header.add(.x_content_type_options, 'nosniff')
	return resp
}

fn text_response(status http.Status, body string) http.Response {
	mut resp := http.new_response(status: status, body: body + '\n')
	resp.header.add(.content_type, 'text/plain; charset=utf-8')
	return resp
}

fn redirect(location string) http.Response {
	mut resp := http.new_response(status: .see_other)
	resp.header.add(.location, location)
	return resp
}

fn redirect_with_cookie(location string, cookie http.Cookie) http.Response {
	mut resp := redirect(location)
	resp.header.add(.set_cookie, cookie.str())
	return resp
}

fn not_found() http.Response {
	return html_response(.not_found, render_not_found())
}

fn internal_error() http.Response {
	return html_response(.internal_server_error, render_error())
}
