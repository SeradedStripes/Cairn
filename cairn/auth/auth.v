module auth

import crypto.bcrypt
import crypto.sha256
import db
import net.http
import time

pub const session_cookie = 'cairn_session'
pub const min_password_length = 8
pub const max_password_length = 72
pub const default_session_ttl_hours = 168

const password_cost = 10
const min_username_length = 3
const max_username_length = 32

// Store is the persistence surface auth needs.
pub interface Store {
mut:
	admin_count() !int
	create_user(team string, username string, password_hash string, is_admin bool) !string
	user_by_uid(uid string) !db.User
	user_by_username(username string) !db.User
	create_session(token_hash string, user_uid string, expires_at string) !
	session_by_token_hash(token_hash string) !db.Session
	delete_session(token_hash string) !
	delete_expired_sessions() !
}

pub struct Auth {
pub mut:
	store             Store
	session_ttl_hours int
}

pub fn new(store Store, session_ttl_hours int) Auth {
	ttl := if session_ttl_hours > 0 { session_ttl_hours } else { default_session_ttl_hours }
	return Auth{
		store:             store
		session_ttl_hours: ttl
	}
}

// needs_setup reports whether no administrator account exists yet.
pub fn (mut a Auth) needs_setup() !bool {
	count := a.store.admin_count()!
	return count == 0
}

pub fn (mut a Auth) register_admin(username string, password string) !db.User {
	clean := username.trim_space()
	if !valid_username(clean) {
		return error('username must be ${min_username_length} to ${max_username_length} characters using letters, digits, dot, dash, or underscore')
	}
	if password.len < min_password_length || password.len > max_password_length {
		return error('password must be ${min_password_length} to ${max_password_length} bytes')
	}
	if (a.store.admin_count()!) > 0 {
		return error('an administrator account already exists')
	}
	password_hash := hash_password(password)!
	uid := a.store.create_user('', clean, password_hash, true)!
	return a.store.user_by_uid(uid)!
}

// login verifies credentials and returns a new session token.
pub fn (mut a Auth) login(username string, password string) !string {
	a.store.delete_expired_sessions() or {}
	user := a.store.user_by_username(username.trim_space()) or {
		return error('invalid username or password')
	}
	if !verify_password(password, user.password_hash) {
		return error('invalid username or password')
	}
	token := db.new_uid()!
	expires_at := time.now().add_seconds(a.session_ttl_hours * 3600).format_rfc3339()
	a.store.create_session(token_hash(token), user.uid, expires_at)!
	return token
}

// validate returns the user for a valid, unexpired session token.
pub fn (mut a Auth) validate(token string) !db.User {
	if token == '' {
		return error('not authenticated')
	}
	hash := token_hash(token)
	session := a.store.session_by_token_hash(hash)!
	if session.expires_at <= time.now().format_rfc3339() {
		a.store.delete_session(hash) or {}
		return error('session expired')
	}
	return a.store.user_by_uid(session.user_uid)!
}

pub fn (mut a Auth) logout(token string) ! {
	if token == '' {
		return
	}
	a.store.delete_session(token_hash(token))!
}

pub fn (a Auth) cookie(token string, secure bool) http.Cookie {
	return http.Cookie{
		name:      session_cookie
		value:     token
		path:      '/'
		max_age:   a.session_ttl_hours * 3600
		secure:    secure
		http_only: true
		same_site: .same_site_lax_mode
	}
}

pub fn (a Auth) clear_cookie() http.Cookie {
	return http.Cookie{
		name:      session_cookie
		value:     ''
		path:      '/'
		max_age:   -1
		http_only: true
		same_site: .same_site_lax_mode
	}
}

fn hash_password(password string) !string {
	return bcrypt.generate_from_password(password.bytes(), password_cost)
}

fn verify_password(password string, password_hash string) bool {
	bcrypt.compare_hash_and_password(password.bytes(), password_hash.bytes()) or { return false }
	return true
}

fn token_hash(token string) string {
	return sha256.hexhash(token)
}

fn valid_username(username string) bool {
	if username.len < min_username_length || username.len > max_username_length {
		return false
	}
	for ch in username {
		if !(ch.is_alnum() || ch == `_` || ch == `-` || ch == `.`) {
			return false
		}
	}
	return true
}
