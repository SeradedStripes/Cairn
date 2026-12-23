module web

import db
import net.http

const max_env_length = 65536

struct EnvEntry {
	key   string
	value string
}

fn parse_env_entries(content string) ![]EnvEntry {
	mut entries := []EnvEntry{}
	for index, raw_line in content.split_into_lines() {
		line := raw_line.trim_right(' \t\r')
		trimmed := line.trim_space()
		if trimmed == '' || trimmed.starts_with('#') {
			continue
		}
		text := if trimmed.starts_with('export ') {
			trimmed[7..].trim_left(' \t')
		} else {
			trimmed
		}
		equals := text.index('=') or {
			return error('Env line ${index + 1} must use KEY=value.')
		}
		key := text[..equals].trim_space()
		if !valid_env_key(key) {
			return error('Env line ${index + 1} has an invalid variable name.')
		}
		entries << EnvEntry{
			key:   key
			value: text[equals + 1..]
		}
	}
	return entries
}

fn valid_env_key(key string) bool {
	if key == '' {
		return false
	}
	for ch in key {
		if !(ch.is_alnum() || ch == `_`) {
			return false
		}
	}
	first := key[0]
	return first == `_` || (first.is_alnum() && !first.is_digit())
}

// env_entry_key returns the variable name of a KEY=value line, or ''.
// Blank lines and comments return ''.
fn env_entry_key(line string) string {
	trimmed := line.trim_right(' \t\r').trim_space()
	if trimmed == '' || trimmed.starts_with('#') {
		return ''
	}
	text := if trimmed.starts_with('export ') {
		trimmed[7..].trim_left(' \t')
	} else {
		trimmed
	}
	equals := text.index('=') or { return '' }
	return text[..equals].trim_space()
}

fn join_env_lines(lines []string) string {
	if lines.len == 0 {
		return ''
	}
	return lines.join('\n') + '\n'
}

// env_set sets one variable in env content.
// The first matching line is replaced in place, later duplicates are dropped,
// and a missing variable is appended. Other lines keep their order.
fn env_set(content string, key string, value string) string {
	mut lines := []string{}
	mut replaced := false
	for line in content.split_into_lines() {
		if env_entry_key(line) != key {
			lines << line
			continue
		}
		if !replaced {
			lines << '${key}=${value}'
			replaced = true
		}
	}
	if !replaced {
		lines << '${key}=${value}'
	}
	return join_env_lines(lines)
}

// env_delete removes every line defining key.
fn env_delete(content string, key string) string {
	mut lines := []string{}
	for line in content.split_into_lines() {
		if env_entry_key(line) == key {
			continue
		}
		lines << line
	}
	return join_env_lines(lines)
}

fn (mut s Server) environment_page(app_uid string, user db.User) http.Response {
	app := s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	return html_response(.ok, render_app_environment(app, app.env, '', user.username,
		s.auth_enabled))
}

fn (mut s Server) environment_response(app_uid string, status http.Status, content string, error_message string, user db.User) http.Response {
	app := s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	return html_response(status, render_app_environment(app, content, error_message,
		user.username, s.auth_enabled))
}

fn (mut s Server) save_environment(req http.Request, app_uid string, user db.User) http.Response {
	if app_uid == '' {
		return not_found()
	}
	s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	form := http.parse_form(req.data)
	content := form['env']
	return s.store_environment(app_uid, content, user)
}

// update_environment_variable edits one variable from the rendered table.
// It keeps the raw text editor as the bulk-edit option.
fn (mut s Server) update_environment_variable(req http.Request, app_uid string, user db.User) http.Response {
	if app_uid == '' {
		return not_found()
	}
	app := s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	form := http.parse_form(req.data)
	key := form['key'].trim_space()
	action := form['action'].trim_space()
	if !valid_env_key(key) {
		return s.environment_response(app_uid, .bad_request, app.env,
			'Variable name must use letters, digits, or underscore and not start with a digit.',
			user)
	}
	value := form['value']
	if value.contains('\n') || value.contains('\r') {
		return s.environment_response(app_uid, .bad_request, app.env,
			'Variable value must be a single line.', user)
	}
	content := if action == 'delete' {
		env_delete(app.env, key)
	} else {
		env_set(app.env, key, value)
	}
	return s.store_environment(app_uid, content, user)
}

fn (mut s Server) upload_environment(req http.Request, app_uid string, user db.User) http.Response {
	if app_uid == '' {
		return not_found()
	}
	s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	content := uploaded_env_content(req) or {
		return s.environment_response(app_uid, .bad_request, '', '${err}', user)
	}
	return s.store_environment(app_uid, content, user)
}

fn (mut s Server) store_environment(app_uid string, content string, user db.User) http.Response {
	if content.len > max_env_length {
		return s.environment_response(app_uid, .bad_request, content,
			'Env content is too large.', user)
	}
	parse_env_entries(content) or {
		return s.environment_response(app_uid, .bad_request, content, '${err}', user)
	}
	s.store.update_app_env(app_uid, content) or {
		return s.environment_response(app_uid, .internal_server_error, content,
			'Could not save the env content.', user)
	}
	return redirect('/apps/' + app_uid + '/environment')
}

fn uploaded_env_content(req http.Request) !string {
	content_type := req.header.get(.content_type) or {
		return error('Upload must use multipart form data.')
	}
	if !content_type.contains('boundary=') {
		return error('Upload must use multipart form data.')
	}
	mut boundary := content_type.all_after('boundary=').all_before(';').trim_space()
	if boundary.starts_with('"') && boundary.ends_with('"') && boundary.len >= 2 {
		boundary = boundary[1..boundary.len - 1]
	}
	if boundary == '' {
		return error('Upload is missing a multipart boundary.')
	}
	_, files := http.parse_multipart_form(req.data, boundary)
	datas := files['envfile'] or { return error('Choose a .env file to upload.') }
	if datas.len == 0 {
		return error('Choose a .env file to upload.')
	}
	return datas[0].data
}
