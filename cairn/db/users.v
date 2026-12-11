module db

import x.json2

pub struct User {
pub:
	uid           string
	team          string
	username      string
	password_hash string
	is_admin      bool
	created_at    string
	updated_at    string
}

pub struct Session {
pub:
	token_hash string
	user_uid   string
	created_at string
	expires_at string
}

// admin_count returns the number of administrator accounts.
pub fn (c Client) admin_count() !int {
	rows := c.query('SELECT count(*) FROM users WHERE is_admin = 1', [])!
	if rows.values.len != 1 || rows.values[0].len != 1 {
		return error('admin count query returned an unexpected shape')
	}
	return rows.values[0][0].int()
}

pub fn (c Client) create_user(team string, username string, password_hash string, is_admin bool) !string {
	uid := new_uid()!
	results := c.execute('INSERT INTO users (uid, team, username, password_hash, is_admin) VALUES (?, ?, ?, ?, ?)',
		[
			Param(uid),
			Param(team),
			Param(username),
			Param(password_hash),
			Param(is_admin),
		])!
	expect_one_affected(results, 'create user')!
	return uid
}

pub fn (c Client) user_by_uid(uid string) !User {
	rows := c.query('SELECT uid, team, username, password_hash, is_admin, created_at, updated_at
		FROM users WHERE uid = ?',
		[Param(uid)])!
	if rows.values.len == 0 {
		return error('user not found: ${uid}')
	}
	return user_from_row(rows.values[0])
}

pub fn (c Client) user_by_username(username string) !User {
	rows := c.query('SELECT uid, team, username, password_hash, is_admin, created_at, updated_at
		FROM users WHERE username = ?',
		[Param(username)])!
	if rows.values.len == 0 {
		return error('user not found: ${username}')
	}
	return user_from_row(rows.values[0])
}

pub fn (c Client) create_session(token_hash string, user_uid string, expires_at string) ! {
	results := c.execute('INSERT INTO sessions (token_hash, user_uid, expires_at) VALUES (?, ?, ?)',
		[
			Param(token_hash),
			Param(user_uid),
			Param(expires_at),
		])!
	expect_one_affected(results, 'create session')!
}

pub fn (c Client) session_by_token_hash(token_hash string) !Session {
	rows := c.query('SELECT token_hash, user_uid, created_at, expires_at FROM sessions WHERE token_hash = ?',
		[
			Param(token_hash),
		])!
	if rows.values.len == 0 {
		return error('session not found')
	}
	return session_from_row(rows.values[0])
}

pub fn (c Client) delete_session(token_hash string) ! {
	c.execute('DELETE FROM sessions WHERE token_hash = ?', [Param(token_hash)])!
}

pub fn (c Client) delete_expired_sessions() ! {
	c.execute("DELETE FROM sessions WHERE expires_at <= strftime('%Y-%m-%dT%H:%M:%fZ', 'now')",
		[])!
}

fn user_from_row(row []json2.Any) !User {
	if row.len != 7 {
		return error('user row has ${row.len} columns, expected 7')
	}
	return User{
		uid:           text(row[0])
		team:          text(row[1])
		username:      text(row[2])
		password_hash: text(row[3])
		is_admin:      row[4].int() != 0
		created_at:    text(row[5])
		updated_at:    text(row[6])
	}
}

fn session_from_row(row []json2.Any) !Session {
	if row.len != 4 {
		return error('session row has ${row.len} columns, expected 4')
	}
	return Session{
		token_hash: text(row[0])
		user_uid:   text(row[1])
		created_at: text(row[2])
		expires_at: text(row[3])
	}
}
