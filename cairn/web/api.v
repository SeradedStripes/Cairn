module web

import crypto.sha256
import db
import net.http
import x.json2

const api_permission_resource_deploy = 'resource-deploy'
const max_api_token_name_length = 64
// api_permissions is the catalog offered on the API page.
// Add new permissions here and they appear in every token form.
const api_permissions = ['resource-deploy']

fn (mut s Server) api_page(user db.User, new_token string, error_message string) http.Response {
	tokens := s.store.api_tokens() or { return internal_error() }
	return html_response(.ok, render_api(tokens, new_token, error_message, user.username,
		s.auth_enabled))
}

fn (mut s Server) create_api_token(req http.Request, user db.User) http.Response {
	form := http.parse_form(req.data)
	name := form['name'].trim_space()
	if name == '' || name.len > max_api_token_name_length {
		return s.api_page(user, '', 'Name must be 1 to ${max_api_token_name_length} characters.')
	}
	plain_uid := db.new_uid() or {
		return s.api_page(user, '', 'Could not create the token.')
	}
	plain := 'cairn_' + plain_uid
	s.store.create_api_token(name, api_token_hash(plain), api_permissions_from_form(form)) or {
		eprintln('cairn api: token could not be created: ${err}')
		return s.api_page(user, '', 'Could not create the token.')
	}
	// The plaintext token is shown once and never stored.
	return s.api_page(user, plain, '')
}

fn (mut s Server) update_api_token_permissions(req http.Request, uid string, _user db.User) http.Response {
	if !s.api_token_exists(uid) {
		return not_found()
	}
	form := http.parse_form(req.data)
	s.store.update_api_token_permissions(uid, api_permissions_from_form(form)) or {
		return internal_error()
	}
	return redirect('/api')
}

fn (mut s Server) delete_api_token(uid string) http.Response {
	if !s.api_token_exists(uid) {
		return not_found()
	}
	s.store.delete_api_token(uid) or { return internal_error() }
	return redirect('/api')
}

fn (s Server) api_token_exists(uid string) bool {
	for token in s.store.api_tokens() or { []db.ApiToken{} } {
		if token.uid == uid {
			return true
		}
	}
	return false
}

fn api_permissions_from_form(form map[string]string) string {
	mut permissions := []string{}
	for permission in api_permissions {
		if form[permission] != '' {
			permissions << permission
		}
	}
	return permissions.join(',')
}

// api_permission_options renders the permission checkboxes for one form.
fn api_permission_options(selected []string) string {
	mut html := ''
	for permission in api_permissions {
		checked := if permission in selected { 'checked' } else { '' }
		html += '<label class="checkbox"><input type="checkbox" name="${permission}" value="1" ${checked}> ${permission}</label>'
	}
	return html
}

// api_deploy queues a deploy or update for one service, authenticated by bearer token.
// With repull=true the image is pulled first (the update action).
fn (mut s Server) api_deploy(req http.Request) http.Response {
	token := api_bearer_token(req) or { return api_error(.unauthorized, 'missing bearer token') }
	stored := s.store.api_token_by_hash(api_token_hash(token)) or {
		return api_error(.unauthorized, 'invalid token')
	}
	if !stored.has_permission(api_permission_resource_deploy) {
		return api_error(.forbidden, 'token lacks the ${api_permission_resource_deploy} permission')
	}
	fields := api_fields(req) or { return api_error(.bad_request, '${err}') }
	service, app_uid := s.api_target_service(fields) or {
		return api_error(.not_found, '${err}')
	}
	repull := fields['repull'].trim_space().to_lower() in ['true', '1', 'yes']
	action := if repull { db.DeploymentAction.update } else { db.DeploymentAction.deploy }
	deployment_uid := s.store.create_deployment(app_uid, service.uid, service.image,
		action) or {
		return api_error(.internal_server_error, 'could not queue the deployment')
	}
	if service.desired_state != 'running' {
		s.store.set_service_desired_state(service.uid, 'running') or {
			return api_error(.internal_server_error, 'could not mark the service as running')
		}
	}
	app_name := s.store.app_by_uid(app_uid) or { db.App{ uid: app_uid } }.name
	mut body := map[string]json2.Any{}
	body['status'] = json2.Any('queued')
	body['app'] = json2.Any(app_name)
	body['service'] = json2.Any(service.name)
	body['service_uid'] = json2.Any(service.uid)
	body['deployment_uid'] = json2.Any(deployment_uid)
	body['action'] = json2.Any(action.str())
	body['repull'] = json2.Any(repull)
	return json_response(.accepted, json2.encode(body))
}

// api_target_service resolves a service by UID or by app and service names.
fn (mut s Server) api_target_service(fields map[string]string) !(db.Service, string) {
	service_uid := fields['service_uid'].trim_space()
	if service_uid != '' {
		service := s.store.service_by_uid(service_uid) or {
			return error('service not found: ${service_uid}')
		}
		return service, service.app_uid
	}
	app_name := fields['app'].trim_space()
	service_name := fields['service'].trim_space()
	if app_name == '' || service_name == '' {
		return error('provide service_uid, or app and service names')
	}
	app := s.store.app_by_name(app_name) or { return error('app not found: ${app_name}') }
	for service in s.store.services(app.uid) or { []db.Service{} } {
		if service.name == service_name {
			return service, app.uid
		}
	}
	return error('service not found: ${service_name}')
}

fn api_bearer_token(req http.Request) ?string {
	header := req.header.get(.authorization) or { return none }
	if !header.starts_with('Bearer ') {
		return none
	}
	token := header.all_after('Bearer ').trim_space()
	if token == '' {
		return none
	}
	return token
}

// api_fields reads form-encoded or JSON object bodies into string fields.
fn api_fields(req http.Request) !map[string]string {
	mut fields := map[string]string{}
	if req.data.trim_space() == '' {
		return fields
	}
	content_type := req.header.get(.content_type) or { '' }
	if content_type.contains('json') {
		document := json2.decode[json2.Any](req.data, json2.DecoderOptions{})!
		if document !is map[string]json2.Any {
			return error('JSON body must be an object')
		}
		for key, value in document.as_map() {
			fields[key] = value.str()
		}
		return fields
	}
	for key, value in http.parse_form(req.data) {
		fields[key] = value
	}
	return fields
}

fn api_token_hash(token string) string {
	return sha256.hexhash(token)
}

fn api_error(status http.Status, message string) http.Response {
	return json_response(status, json2.encode({
		'error': json2.Any(message)
	}))
}

fn json_response(status http.Status, body string) http.Response {
	mut resp := http.new_response(status: status, body: body + '\n')
	resp.header.add(.content_type, 'application/json; charset=utf-8')
	resp.header.add(.cache_control, 'no-store')
	return resp
}
