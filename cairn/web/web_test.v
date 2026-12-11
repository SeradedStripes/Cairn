module web

import auth
import db
import net.http

struct TestStore {
mut:
	users    map[string]db.User
	sessions map[string]db.Session
}

fn new_test_store() TestStore {
	return TestStore{
		users:    map[string]db.User{}
		sessions: map[string]db.Session{}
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

fn test_escape_html() {
	assert escape_html('<script>alert("x")</script>') == '&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;'
	assert escape_html('a & b') == 'a &amp; b'
	assert escape_html("it's") == 'it&#39;s'
}

fn test_unknown_path_returns_404() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(get_request('/missing'))
	assert resp.status_code == 404
	assert resp.body.contains('Not found')
}

fn test_root_requires_login() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(get_request('/'))
	assert resp.status_code == 303
	assert resp.header.get(.location)! == '/login'
}

fn test_setup_page_when_no_admin() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(get_request('/setup'))
	assert resp.status_code == 200
	assert resp.body.contains('Create the first administrator account')
	assert resp.body.contains('href="/style.css"')
	assert resp.header.get(.content_type)! == 'text/html; charset=utf-8'
}

fn test_stylesheet_is_embedded_and_served() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(get_request('/style.css'))
	assert resp.status_code == 200
	assert resp.header.get(.content_type)! == 'text/css; charset=utf-8'
	assert resp.body.contains('font-family')
}

fn test_login_redirects_to_setup_when_no_admin() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(get_request('/login'))
	assert resp.status_code == 303
	assert resp.header.get(.location)! == '/setup'
}

fn test_setup_rejects_mismatched_passwords() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(post_request('/setup', 'username=admin&password=longpassword123&confirm=otherpassword123'))
	assert resp.status_code == 400
	assert resp.body.contains('Passwords do not match.')
}

fn test_setup_rejects_short_password() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(post_request('/setup', 'username=admin&password=short&confirm=short'))
	assert resp.status_code == 400
	assert resp.body.contains('password must be 8 to 72 bytes')
}

fn test_setup_creates_admin_and_signs_in() {
	mut server := new(auth.new(new_test_store(), 1))
	resp := server.handle(post_request('/setup', 'username=admin&password=longpassword123&confirm=longpassword123'))
	assert resp.status_code == 303
	assert resp.header.get(.location)! == '/'
	token := cookie_value(resp.header.get(.set_cookie)!, auth.session_cookie)!
	assert token.len == 26
	index := server.handle(get_request_with_cookie('/', token))
	assert index.status_code == 200
	assert index.body.contains('Signed in as <strong>admin</strong>')
}

fn test_login_rejects_bad_password() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1))
	server.auth.register_admin('admin', 'longpassword123')!
	resp := server.handle(post_request('/login', 'username=admin&password=wrongpassword'))
	assert resp.status_code == 401
	assert resp.body.contains('Invalid username or password.')
}

fn test_login_sets_session_cookie() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1))
	server.auth.register_admin('admin', 'longpassword123')!
	resp := server.handle(post_request('/login', 'username=admin&password=longpassword123'))
	assert resp.status_code == 303
	assert resp.header.get(.location)! == '/'
	token := cookie_value(resp.header.get(.set_cookie)!, auth.session_cookie)!
	assert token.len == 26
}

fn test_logout_clears_cookie() {
	mut store := new_test_store()
	mut server := new(auth.new(store, 1))
	server.auth.register_admin('admin', 'longpassword123')!
	login := server.handle(post_request('/login', 'username=admin&password=longpassword123'))
	token := cookie_value(login.header.get(.set_cookie)!, auth.session_cookie)!
	resp := server.handle(post_request_with_cookie('/logout', '', token))
	assert resp.status_code == 303
	assert resp.header.get(.location)! == '/login'
	assert resp.header.get(.set_cookie)!.contains('Max-Age=0')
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
