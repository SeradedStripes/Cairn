module auth

import db
import time

struct FakeStore {
mut:
	users    map[string]db.User
	sessions map[string]db.Session
}

fn new_store() FakeStore {
	return FakeStore{
		users:    map[string]db.User{}
		sessions: map[string]db.Session{}
	}
}

fn (mut s FakeStore) admin_count() !int {
	mut count := 0
	for _, user in s.users {
		if user.is_admin {
			count++
		}
	}
	return count
}

fn (mut s FakeStore) create_user(team string, username string, password_hash string, is_admin bool) !string {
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

fn (mut s FakeStore) user_by_uid(uid string) !db.User {
	return s.users[uid] or { error('user not found: ${uid}') }
}

fn (mut s FakeStore) user_by_username(username string) !db.User {
	for _, user in s.users {
		if user.username == username {
			return user
		}
	}
	return error('user not found: ${username}')
}

fn (mut s FakeStore) create_session(token_hash string, user_uid string, expires_at string) ! {
	s.sessions[token_hash] = db.Session{
		token_hash: token_hash
		user_uid:   user_uid
		created_at: '2026-01-01T00:00:00.000Z'
		expires_at: expires_at
	}
}

fn (mut s FakeStore) session_by_token_hash(token_hash string) !db.Session {
	return s.sessions[token_hash] or { error('session not found') }
}

fn (mut s FakeStore) delete_session(token_hash string) ! {
	s.sessions.delete(token_hash)
}

fn (mut s FakeStore) delete_expired_sessions() ! {
	now := time.now().format_rfc3339()
	mut expired := []string{}
	for key, session in s.sessions {
		if session.expires_at <= now {
			expired << key
		}
	}
	for key in expired {
		s.sessions.delete(key)
	}
}

fn test_register_admin_hashes_password() {
	mut store := new_store()
	mut a := new(store, 1)
	assert a.needs_setup()!
	user := a.register_admin('admin', 'correct horse battery')!
	assert user.username == 'admin'
	assert user.is_admin
	assert user.team == ''
	assert user.password_hash != 'correct horse battery'
	assert user.password_hash.starts_with('$2')
	assert !a.needs_setup()!
}

fn test_register_admin_validates_input() {
	mut store := new_store()
	mut a := new(store, 1)
	a.register_admin('ab', 'correct horse battery') or {
		assert '${err}'.contains('username must')
		return
	}
	assert false, 'expected short username to fail'
}

fn test_register_admin_rejects_short_password() {
	mut store := new_store()
	mut a := new(store, 1)
	a.register_admin('admin', 'short') or {
		assert '${err}'.contains('password must')
		return
	}
	assert false, 'expected short password to fail'
}

fn test_register_admin_only_once() {
	mut store := new_store()
	mut a := new(store, 1)
	a.register_admin('admin', 'correct horse battery')!
	a.register_admin('other', 'correct horse battery') or {
		assert '${err}'.contains('administrator account already exists')
		return
	}
	assert false, 'expected second administrator to fail'
}

fn test_login_and_validate() {
	mut store := new_store()
	mut a := new(store, 1)
	a.register_admin('admin', 'correct horse battery')!
	token := a.login('admin', 'correct horse battery')!
	assert token.len == 26
	user := a.validate(token)!
	assert user.username == 'admin'
	a.logout(token)!
	a.validate(token) or {
		assert '${err}'.contains('session not found') || '${err}'.contains('not authenticated')
		return
	}
	assert false, 'expected logged out session to fail'
}

fn test_login_rejects_wrong_password() {
	mut store := new_store()
	mut a := new(store, 1)
	a.register_admin('admin', 'correct horse battery')!
	a.login('admin', 'wrong password') or {
		assert '${err}'.contains('invalid username or password')
		return
	}
	assert false, 'expected wrong password to fail'
}

fn test_login_rejects_unknown_user() {
	mut store := new_store()
	mut a := new(store, 1)
	a.login('missing', 'correct horse battery') or {
		assert '${err}'.contains('invalid username or password')
		return
	}
	assert false, 'expected unknown user to fail'
}

fn test_validate_rejects_expired_session() {
	mut store := new_store()
	mut a := new(store, 1)
	user := a.register_admin('admin', 'correct horse battery')!
	token := 'expired-token'
	store.sessions[token_hash(token)] = db.Session{
		token_hash: token_hash(token)
		user_uid:   user.uid
		created_at: '2020-01-01T00:00:00.000Z'
		expires_at: '2020-01-01T00:00:00.000Z'
	}
	a.validate(token) or {
		assert '${err}'.contains('session expired')
		return
	}
	assert false, 'expected expired session to fail'
}

fn test_session_cookie_attributes() {
	a := new(new_store(), 2)
	cookie := a.cookie('token', true)
	assert cookie.name == session_cookie
	assert cookie.value == 'token'
	assert cookie.path == '/'
	assert cookie.max_age == 7200
	assert cookie.http_only
	assert cookie.secure
	assert cookie.same_site == .same_site_lax_mode
}

fn test_clear_cookie_expires_now() {
	a := new(new_store(), 2)
	cookie := a.clear_cookie()
	assert cookie.name == session_cookie
	assert cookie.value == ''
	assert cookie.max_age == -1
	assert cookie.http_only
}

fn test_password_hash_roundtrip() {
	hash := hash_password('correct horse battery')!
	assert verify_password('correct horse battery', hash)
	assert !verify_password('wrong password', hash)
}

fn test_token_hash_is_sha256() {
	assert token_hash('abc').len == 64
	assert token_hash('abc') == token_hash('abc')
	assert token_hash('abc') != token_hash('abd')
}

fn test_valid_username() {
	assert valid_username('admin')
	assert valid_username('team.admin-1')
	assert !valid_username('ab')
	assert !valid_username('bad name')
	assert !valid_username('')
}
