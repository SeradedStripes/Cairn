module web

import auth
import containerd
import db
import net.http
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
	containers_fn      fn () ![]containerd.Container
	containers_enabled bool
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
		no_containers, false)
}

pub fn run_with_runtime(addr string, auth_service auth.Auth, store Store, auth_enabled bool, update_manager updater.ServerUpdateManager, traefik_sync updater.TraefikSyncConfig, containers_fn fn () ![]containerd.Container, containers_enabled bool) {
	mut handler := new_with_traefik_sync(auth_service, store, auth_enabled, update_manager,
		traefik_sync)
	if containers_enabled {
		handler.set_container_lister(containers_fn)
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
	path := req.url.all_before('?')
	if s.auth_enabled && !is_public_path(path) {
		user := s.current_user(req) or { return redirect('/login') }
		return s.route(req, path, user)
	}
	return s.route(req, path, db.User{})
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
				else {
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
	info := s.server_info()
	status := s.update_manager.status()
	email := s.store.get_setting('letsencrypt_email') or { '' }
	return html_response(.ok, render_server(info, status, email, '', user.username, s.auth_enabled))
}

fn (mut s Server) set_letsencrypt_email(req http.Request, user db.User) http.Response {
	if !s.auth_enabled {
		return text_response(.forbidden, 'LetsEncrypt email requires authentication')
	}
	form := http.parse_form(req.data)
	email := form['email'].trim_space()
	if email != '' && !valid_email(email) {
		info := s.server_info()
		status := s.update_manager.status()
		return html_response(.bad_request, render_server(info, status, email,
			'Enter a valid email address.', user.username, s.auth_enabled))
	}
	s.store.set_setting('letsencrypt_email', email) or {
		eprintln('cairn server: LetsEncrypt email could not be saved: ${err}')
		return text_response(.internal_server_error, 'LetsEncrypt email could not be saved.')
	}
	if s.traefik_sync.enabled {
		all_services := s.store.all_services() or { []db.Service{} }
		updater.sync_traefik_entrypoints(s.traefik_sync, all_services, email) or {
			eprintln('cairn server: Traefik entrypoint sync failed: ${err}')
		}
	}
	return redirect('/server')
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
		|| path == '/new-app.js' || path == '/sidebar.js'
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
