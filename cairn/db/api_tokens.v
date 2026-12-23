module db

import x.json2

// ApiToken is a bearer token for automation.
// The plaintext token is never stored, only its hash.
// Permissions is a comma-separated list.
pub struct ApiToken {
pub:
	uid         string
	name        string
	permissions string
	created_at  string
	updated_at  string
}

pub fn (t ApiToken) permission_list() []string {
	mut result := []string{}
	for permission in t.permissions.split(',') {
		trimmed := permission.trim_space()
		if trimmed != '' {
			result << trimmed
		}
	}
	return result
}

pub fn (t ApiToken) has_permission(permission string) bool {
	return permission in t.permission_list()
}

pub fn (mut c Client) create_api_token(name string, token_hash string, permissions string) !string {
	uid := new_uid()!
	results := c.execute('INSERT INTO api_tokens (uid, name, token_hash, permissions) VALUES (?, ?, ?, ?)',
		[
			Param(uid),
			Param(name),
			Param(token_hash),
			Param(permissions),
		])!
	expect_one_affected(results, 'create api token')!
	return uid
}

pub fn (c Client) api_tokens() ![]ApiToken {
	rows := c.query('SELECT uid, name, permissions, created_at, updated_at FROM api_tokens ORDER BY name',
		[])!
	mut tokens := []ApiToken{cap: rows.values.len}
	for row in rows.values {
		tokens << api_token_from_row(row)!
	}
	return tokens
}

pub fn (c Client) api_token_by_hash(token_hash string) !ApiToken {
	rows := c.query('SELECT uid, name, permissions, created_at, updated_at FROM api_tokens WHERE token_hash = ?',
		[Param(token_hash)])!
	if rows.values.len == 0 {
		return error('api token not found')
	}
	return api_token_from_row(rows.values[0])
}

pub fn (mut c Client) update_api_token_permissions(uid string, permissions string) ! {
	results := c.execute("UPDATE api_tokens SET permissions = ?, updated_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')) WHERE uid = ?",
		[
			Param(permissions),
			Param(uid),
		])!
	expect_one_affected(results, 'update api token permissions')!
}

pub fn (mut c Client) delete_api_token(uid string) ! {
	c.execute('DELETE FROM api_tokens WHERE uid = ?', [Param(uid)])!
}

fn api_token_from_row(row []json2.Any) !ApiToken {
	if row.len != 5 {
		return error('api token row has ${row.len} columns, expected 5')
	}
	return ApiToken{
		uid:         text(row[0])
		name:        text(row[1])
		permissions: text(row[2])
		created_at:  text(row[3])
		updated_at:  text(row[4])
	}
}
