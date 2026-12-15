module web

import net.http

fn (mut s Server) setup_page(_req http.Request) http.Response {
	if !s.auth_enabled {
		return redirect('/')
	}
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if !needs_setup {
		return redirect('/login')
	}
	return html_response(.ok, render_setup('', ''))
}

fn (mut s Server) setup(req http.Request) http.Response {
	if !s.auth_enabled {
		return redirect('/')
	}
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if !needs_setup {
		return redirect('/login')
	}
	form := http.parse_form(req.data)
	username := form['username'].trim_space()
	password := form['password']
	if password != form['confirm'] {
		return html_response(.bad_request, render_setup(username, 'Passwords do not match.'))
	}
	s.auth.register_admin(username, password) or {
		return html_response(.bad_request, render_setup(username, setup_error(err)))
	}
	token := s.auth.login(username, password) or { return redirect('/login') }
	return redirect_with_cookie('/', s.auth.cookie(token, is_secure(req)))
}

fn setup_error(err IError) string {
	message := err.str()
	if message.contains('UNIQUE constraint failed') {
		return 'That username is already taken.'
	}
	if message.contains('administrator account already exists') {
		return 'An administrator account already exists.'
	}
	if message.contains('username must') || message.contains('password must') {
		return message
	}
	return 'Could not create the administrator account.'
}
