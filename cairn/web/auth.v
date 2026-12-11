module web

import auth
import db
import net.http

fn (mut s Server) login_page(req http.Request) http.Response {
	if !s.auth_enabled {
		return redirect('/')
	}
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if needs_setup {
		return redirect('/setup')
	}
	if s.is_logged_in(req) {
		return redirect('/')
	}
	return html_response(.ok, render_login('', ''))
}

fn (mut s Server) login(req http.Request) http.Response {
	if !s.auth_enabled {
		return redirect('/')
	}
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if needs_setup {
		return redirect('/setup')
	}
	form := http.parse_form(req.data)
	username := form['username'].trim_space()
	token := s.auth.login(username, form['password']) or {
		return html_response(.unauthorized, render_login(username, 'Invalid username or password.'))
	}
	return redirect_with_cookie('/', s.auth.cookie(token, is_secure(req)))
}

fn (mut s Server) logout(req http.Request) http.Response {
	if !s.auth_enabled {
		return redirect('/')
	}
	if cookie := req.cookie(auth.session_cookie) {
		s.auth.logout(cookie.value) or {}
	}
	mut resp := redirect('/login')
	resp.header.add(.set_cookie, s.auth.clear_cookie().str())
	return resp
}

fn (mut s Server) current_user(req http.Request) !db.User {
	cookie := req.cookie(auth.session_cookie) or { return error('not authenticated') }
	return s.auth.validate(cookie.value)
}

fn (mut s Server) is_logged_in(req http.Request) bool {
	s.current_user(req) or { return false }
	return true
}

fn is_secure(req http.Request) bool {
	proto := req.header.get(.x_forwarded_proto) or { '' }
	return proto == 'https'
}
