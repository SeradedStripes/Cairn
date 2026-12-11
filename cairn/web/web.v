module web

import auth
import db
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
	return html_response(.ok, layout('Cairn', index_body(user.username)))
}

fn (mut s Server) login_page(req http.Request) http.Response {
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if needs_setup {
		return redirect('/setup')
	}
	if s.is_logged_in(req) {
		return redirect('/')
	}
	return html_response(.ok, layout('Sign in', login_form('', '')))
}

fn (mut s Server) setup_page(req http.Request) http.Response {
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if !needs_setup {
		return redirect('/login')
	}
	return html_response(.ok, layout('Set up Cairn', setup_form('', '')))
}

fn (mut s Server) setup(req http.Request) http.Response {
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if !needs_setup {
		return redirect('/login')
	}
	form := http.parse_form(req.data)
	username := form['username'].trim_space()
	password := form['password']
	if password != form['confirm'] {
		return html_response(.bad_request, layout('Set up Cairn', setup_form(username,
			'Passwords do not match.')))
	}
	s.auth.register_admin(username, password) or {
		return html_response(.bad_request, layout('Set up Cairn', setup_form(username,
			setup_error(err))))
	}
	token := s.auth.login(username, password) or { return redirect('/login') }
	return redirect_with_cookie('/', s.auth.cookie(token, is_secure(req)))
}

fn (mut s Server) login(req http.Request) http.Response {
	needs_setup := s.auth.needs_setup() or { return internal_error() }
	if needs_setup {
		return redirect('/setup')
	}
	form := http.parse_form(req.data)
	username := form['username'].trim_space()
	token := s.auth.login(username, form['password']) or {
		return html_response(.unauthorized, layout('Sign in', login_form(username, 'Invalid username or password.')))
	}
	return redirect_with_cookie('/', s.auth.cookie(token, is_secure(req)))
}

fn (mut s Server) logout(req http.Request) http.Response {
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

fn layout(title string, body string) string {
	return '<!doctype html>\n' + '<html lang="en">\n' + '<head>\n' + '<meta charset="utf-8">\n' +
		'<meta name="viewport" content="width=device-width, initial-scale=1">\n' +
		'<title>${escape_html(title)} - Cairn</title>\n' +
		'<style>body{font-family:system-ui,sans-serif;max-width:40rem;margin:3rem auto;padding:0 1rem;line-height:1.5}label{display:block;margin:1rem 0}input{display:block;width:100%;padding:.5rem;box-sizing:border-box}.error{color:#b00020}button{padding:.5rem 1rem}</style>\n' +
		'</head>\n' + '<body>\n' + body + '\n' + '</body>\n' + '</html>'
}

fn index_body(username string) string {
	return '<h1>Cairn</h1>' + '<p>Signed in as <strong>${escape_html(username)}</strong>.</p>' +
		'<p>App and deployment views are coming next.</p>' +
		'<form method="post" action="/logout"><button type="submit">Sign out</button></form>'
}

fn login_form(username string, error_message string) string {
	return '<h1>Sign in</h1>' + field_error(error_message) +
		'<form method="post" action="/login">' +
		'<label>Username <input name="username" value="${escape_html(username)}" autocomplete="username" required></label>' +
		'<label>Password <input type="password" name="password" autocomplete="current-password" required></label>' +
		'<button type="submit">Sign in</button>' + '</form>'
}

fn setup_form(username string, error_message string) string {
	return '<h1>Set up Cairn</h1>' + '<p>Create the first administrator account.</p>' +
		field_error(error_message) + '<form method="post" action="/setup">' +
		'<label>Username <input name="username" value="${escape_html(username)}" autocomplete="username" required></label>' +
		'<label>Password <input type="password" name="password" autocomplete="new-password" required></label>' +
		'<label>Confirm password <input type="password" name="confirm" autocomplete="new-password" required></label>' +
		'<p>Passwords must be at least ${auth.min_password_length} characters.</p>' +
		'<button type="submit">Create account</button>' + '</form>'
}

fn field_error(message string) string {
	if message == '' {
		return ''
	}
	return '<p class="error">${escape_html(message)}</p>'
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
	return html_response(.not_found, layout('Not found', '<h1>Not found</h1><p><a href="/">Go home</a></p>'))
}

fn internal_error() http.Response {
	return html_response(.internal_server_error, layout('Error', '<h1>Something went wrong</h1><p>Try again later.</p>'))
}

fn escape_html(value string) string {
	return value.replace('&', '&amp;').replace('"', '&quot;').replace("'", '&#39;').replace('<',
		'&lt;').replace('>', '&gt;')
}
