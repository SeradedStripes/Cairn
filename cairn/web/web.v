module web

import auth
import net.http

pub struct Server {
mut:
	auth auth.Auth
}

pub fn new(auth_service auth.Auth) Server {
	return Server{
		auth: auth_service
	}
}

pub fn run(addr string, auth_service auth.Auth) {
	mut server := http.Server{}
	server.addr = addr
	server.handler = new(auth_service)
	server.listen_and_serve()
}

pub fn (mut s Server) handle(req http.Request) http.Response {
	path := req.url.all_before('?')
	match req.method {
		.get {
			return match path {
				'/' { s.index(req) }
				'/login' { s.login_page(req) }
				'/setup' { s.setup_page(req) }
				'/style.css' { stylesheet_response() }
				else { not_found() }
			}
		}
		.post {
			return match path {
				'/login' { s.login(req) }
				'/setup' { s.setup(req) }
				'/logout' { s.logout(req) }
				else { not_found() }
			}
		}
		else {
			return text_response(.method_not_allowed, 'method not allowed')
		}
	}
}

fn (mut s Server) index(req http.Request) http.Response {
	user := s.current_user(req) or { return redirect('/login') }
	return html_response(.ok, render_index(user.username))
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
