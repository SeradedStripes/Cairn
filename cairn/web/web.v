module web

import auth
import db
import net.http

const recent_deployment_limit = 50

pub struct Server {
mut:
	auth         auth.Auth
	store        Store
	auth_enabled bool
}

pub fn new(auth_service auth.Auth, store Store, auth_enabled bool) Server {
	return Server{
		auth:         auth_service
		store:        store
		auth_enabled: auth_enabled
	}
}

pub fn run(addr string, auth_service auth.Auth, store Store, auth_enabled bool) {
	mut server := http.Server{}
	server.addr = addr
	server.handler = new(auth_service, store, auth_enabled)
	server.listen_and_serve()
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
				'/apps/new' {
					return s.new_app_page(user)
				}
				'/style.css' {
					return stylesheet_response()
				}
				else {
					if path.starts_with('/apps/') {
						return s.app_page(path.all_after('/apps/'), user)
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
				'/apps' {
					return s.create_app(req, user)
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
	return html_response(.ok, render_app(app, services, deployments, '', user.username,
		s.auth_enabled))
}

fn (mut s Server) deployments_page(user db.User) http.Response {
	deployments := s.store.recent_deployments(recent_deployment_limit) or {
		return internal_error()
	}
	return html_response(.ok, render_recent_deployments(deployments, user.username, s.auth_enabled))
}

fn is_public_path(path string) bool {
	return path == '/login' || path == '/setup' || path == '/style.css'
}

fn stylesheet_response() http.Response {
	mut resp := http.new_response(status: .ok, body: stylesheet)
	resp.header.add(.content_type, 'text/css; charset=utf-8')
	resp.header.add(.cache_control, 'public, max-age=3600')
	return resp
}

fn html_response(status http.Status, body string) http.Response {
	mut resp := http.new_response(status: status, body: body)
	resp.header.add(.content_type, 'text/html; charset=utf-8')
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
