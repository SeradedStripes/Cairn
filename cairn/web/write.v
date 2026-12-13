module web

import db
import net.http

const max_app_name_length = 64
const max_description_length = 1024
const max_service_name_length = 64
const max_image_length = 255
const max_compose_length = 65536

fn (mut s Server) new_app_page(user db.User) http.Response {
	return html_response(.ok, render_new_app('', '', '', '', user.username, s.auth_enabled))
}

fn (mut s Server) create_app(req http.Request, user db.User) http.Response {
	form := http.parse_form(req.data)
	name := form['name'].trim_space()
	description := form['description'].trim_space()
	compose := form['compose']
	if !valid_name(name, max_app_name_length) {
		return html_response(.bad_request, render_new_app(name, description, compose,
			'Name must be 1 to ${max_app_name_length} characters using letters, digits, dot, dash, or underscore.',
			user.username, s.auth_enabled))
	}
	if description.len > max_description_length {
		return html_response(.bad_request, render_new_app(name, description, compose,
			'Description must be at most ${max_description_length} characters.', user.username,
			s.auth_enabled))
	}
	if compose.len > max_compose_length {
		return html_response(.bad_request, render_new_app(name, description, compose,
			'Compose source is too large.', user.username, s.auth_enabled))
	}
	detected := detect_services(compose) or {
		return html_response(.bad_request, render_new_app(name, description, compose,
			'${err}', user.username, s.auth_enabled))
	}
	mut services := []db.NewService{cap: detected.len}
	for service in detected {
		if !valid_name(service.name, max_service_name_length) {
			return html_response(.bad_request, render_new_app(name, description, compose,
				'Compose service name ${service.name} must be 1 to ${max_service_name_length} characters using letters, digits, dot, dash, or underscore.',
				user.username, s.auth_enabled))
		}
		if service.image != '' && !valid_image(service.image) {
			return html_response(.bad_request, render_new_app(name, description, compose,
				'Compose service ${service.name} has an invalid image.', user.username,
				s.auth_enabled))
		}
		services << db.NewService{
			name:    service.name
			image:   service.image
			rolling: form['rolling_${service.name}'] != ''
		}
	}
	uid := s.store.create_app_with_services(name, description, compose, services) or {
		message := if err.str().contains('UNIQUE constraint failed') {
			'An app with that name already exists.'
		} else {
			'Could not create the app.'
		}
		return html_response(.bad_request, render_new_app(name, description, compose, message,
			user.username, s.auth_enabled))
	}
	return redirect('/apps/' + uid)
}

fn (mut s Server) fetch_compose_file(req http.Request) http.Response {
	form := http.parse_form(req.data)
	compose := fetch_compose(form['url']) or {
		return text_response(.bad_request, '${err}')
	}
	return compose_response(compose)
}

fn (mut s Server) create_service(req http.Request, app_uid string, user db.User) http.Response {
	if app_uid == '' {
		return not_found()
	}
	form := http.parse_form(req.data)
	name := form['name'].trim_space()
	image := form['image'].trim_space()
	if !valid_name(name, max_service_name_length) {
		return s.app_response(app_uid, .bad_request, 'Service name must be 1 to ${max_service_name_length} characters using letters, digits, dot, dash, or underscore.',
			user)
	}
	if !valid_image(image) {
		return s.app_response(app_uid, .bad_request, 'Image must be 1 to ${max_image_length} characters with no whitespace.',
			user)
	}
	rolling := form['rolling'] != ''
	s.store.create_service(app_uid, name, image, rolling) or {
		return s.app_response(app_uid, .internal_server_error, 'Could not add the service.',
			user)
	}
	return redirect('/apps/' + app_uid)
}

fn (mut s Server) deploy_service(app_uid string, service_uid string, user db.User) http.Response {
	if app_uid == '' || service_uid == '' {
		return not_found()
	}
	service := s.store.service_by_uid(service_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	if service.app_uid != app_uid {
		return not_found()
	}
	s.store.create_deployment(app_uid, service_uid, service.image) or {
		return s.app_response(app_uid, .internal_server_error, 'Could not queue the deployment.',
			user)
	}
	return redirect('/apps/' + app_uid)
}

fn (mut s Server) app_post(req http.Request, rest string, user db.User) http.Response {
	parts := rest.split('/')
	if parts.len == 2 && parts[0] != '' && parts[1] == 'services' {
		return s.create_service(req, parts[0], user)
	}
	if parts.len == 4 && parts[0] != '' && parts[1] == 'services' && parts[2] != ''
		&& parts[3] == 'deploy' {
		return s.deploy_service(parts[0], parts[2], user)
	}
	return not_found()
}

fn (mut s Server) app_response(app_uid string, status http.Status, service_error string, user db.User) http.Response {
	app := s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	services := s.store.services(app_uid) or { return internal_error() }
	deployments := s.store.deployments(app_uid) or { return internal_error() }
	return html_response(status, render_app(app, services, deployments, service_error,
		user.username, s.auth_enabled))
}

fn valid_name(value string, max int) bool {
	if value == '' || value.len > max {
		return false
	}
	for ch in value {
		if !(ch.is_alnum() || ch == `_` || ch == `-` || ch == `.`) {
			return false
		}
	}
	return true
}

fn valid_image(value string) bool {
	if value == '' || value.len > max_image_length {
		return false
	}
	for ch in value {
		if ch == ` ` || ch == `\t` || ch == `\n` || ch == `\r` {
			return false
		}
	}
	return true
}
