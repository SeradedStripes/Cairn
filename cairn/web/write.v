module web

import db
import net.http
import proxy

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
			rolling: false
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

fn (mut s Server) deploy_service(app_uid string, service_uid string, action db.DeploymentAction, user db.User) http.Response {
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
	if action == .update && service.image.trim_space() == '' {
		return s.app_response(app_uid, .bad_request,
			'Service ${service.name} has no image to pull.', user)
	}
	s.store.create_deployment(app_uid, service_uid, service.image, action) or {
		message := if action == .update {
			'Could not queue the image update.'
		} else {
			'Could not queue the deployment.'
		}
		return s.app_response(app_uid, .internal_server_error, message, user)
	}
	if service.desired_state != 'running' {
		s.store.set_service_desired_state(service_uid, 'running') or {
			return s.app_response(app_uid, .internal_server_error,
				'Could not mark the service as running.', user)
		}
	}
	return redirect('/apps/' + app_uid)
}

fn (mut s Server) app_action(app_uid string, action db.DeploymentAction, user db.User) http.Response {
	if app_uid == '' {
		return not_found()
	}
	s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	services := s.store.services(app_uid) or { return internal_error() }
	mut queued := 0
	for service in services {
		mut applies := false
		match action {
			.deploy { applies = service.desired_state != 'running' }
			.stop { applies = service.desired_state == 'running' }
			.restart { applies = service.desired_state == 'running' }
			.update { applies = true }
		}
		if !applies {
			continue
		}
		s.store.create_deployment(app_uid, service.uid, service.image, action) or {
			return s.app_response(app_uid, .internal_server_error,
				'Could not queue the ${action} action.', user)
		}
		queued++
		desired := if action == .stop { 'stopped' } else { 'running' }
		if service.desired_state != desired {
			s.store.set_service_desired_state(service.uid, desired) or {
				return s.app_response(app_uid, .internal_server_error,
					'Could not update the service state.', user)
			}
		}
	}
	if queued == 0 {
		message := match action {
			.deploy { 'This app is already started.' }
			.stop { 'This app is already stopped.' }
			.restart { 'Start this app before restarting it.' }
			.update { 'This app has nothing to update.' }
		}
		if services.len == 0 {
			return s.app_response(app_uid, .bad_request, 'This app has no services.', user)
		}
		return s.app_response(app_uid, .bad_request, message, user)
	}
	return redirect('/apps/' + app_uid)
}

fn (mut s Server) settings_page(app_uid string, user db.User) http.Response {
	return s.settings_response(app_uid, .ok, '', user)
}

fn (mut s Server) settings_response(app_uid string, status http.Status, error_message string, user db.User) http.Response {
	app := s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	services := s.store.services(app_uid) or { return internal_error() }
	mut onion_by_service := map[string]db.OnionIdentity{}
	for identity in s.store.onion_identities() or { []db.OnionIdentity{} } {
		onion_by_service[identity.service_uid] = identity
	}
	return html_response(status, render_app_settings(app, services, onion_by_service,
		error_message, user.username, s.auth_enabled))
}

fn (mut s Server) save_settings(req http.Request, app_uid string, user db.User) http.Response {
	if app_uid == '' {
		return not_found()
	}
	s.store.app_by_uid(app_uid) or {
		if err.str().contains('not found') {
			return not_found()
		}
		return internal_error()
	}
	services := s.store.services(app_uid) or { return internal_error() }
	form := http.parse_form(req.data)
	name := form['name'].trim_space()
	description := form['description'].trim_space()
	compose := form['compose']
	if !valid_name(name, max_app_name_length) {
		return s.settings_response(app_uid, .bad_request,
			'Name must be 1 to ${max_app_name_length} characters using letters, digits, dot, dash, or underscore.',
			user)
	}
	if description.len > max_description_length {
		return s.settings_response(app_uid, .bad_request,
			'Description must be at most ${max_description_length} characters.', user)
	}
	if compose.len > max_compose_length {
		return s.settings_response(app_uid, .bad_request, 'Compose source is too large.',
			user)
	}
	detected := detect_services(compose) or {
		return s.settings_response(app_uid, .bad_request, '${err}', user)
	}
	mut detected_by_name := map[string]DetectedService{}
	for service in detected {
		if !valid_name(service.name, max_service_name_length) {
			return s.settings_response(app_uid, .bad_request,
				'Compose service name ${service.name} must be 1 to ${max_service_name_length} characters using letters, digits, dot, dash, or underscore.',
				user)
		}
		if service.image != '' && !valid_image(service.image) {
			return s.settings_response(app_uid, .bad_request,
				'Compose service ${service.name} has an invalid image.', user)
		}
		detected_by_name[service.name] = service
	}
	if detected.len != services.len {
		return s.settings_response(app_uid, .bad_request,
			'Compose services must match the existing services. Add or remove services from the app page.',
			user)
	}
	for service in services {
		if service.name !in detected_by_name {
			return s.settings_response(app_uid, .bad_request,
				'Compose services must match the existing services. Add or remove services from the app page.',
				user)
		}
	}
	s.store.update_app(app_uid, name, description, compose) or {
		message := if err.str().contains('UNIQUE constraint failed') {
			'An app with that name already exists.'
		} else {
			'Could not save settings.'
		}
		return s.settings_response(app_uid, .bad_request, message, user)
	}
	return redirect('/apps/' + app_uid + '/settings')
}

// save_service_settings updates one service's rolling routing from its table row.
fn (mut s Server) save_service_settings(req http.Request, app_uid string, service_uid string, user db.User) http.Response {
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
	form := http.parse_form(req.data)
	rolling := form['rolling'] != ''
	https_enabled := form['https'] != ''
	http_host := form['http_host'].trim_space()
	mut http_port := 0
	port_text := form['http_port'].trim_space()
	if port_text != '' {
		http_port = port_text.int()
		if port_text != http_port.str() {
			return s.settings_response(app_uid, .bad_request,
				'Service ${service.name} HTTP port must be a number.', user)
		}
	}
	tcp_routes := form['tcp_routes'].trim_space()
	udp_routes := form['udp_routes'].trim_space()
	tor_enabled := form['tor'] != ''
	mut tor_port := 0
	tor_port_text := form['tor_port'].trim_space()
	if tor_port_text != '' {
		tor_port = tor_port_text.int()
		if tor_port_text != tor_port.str() {
			return s.settings_response(app_uid, .bad_request,
				'Service ${service.name} Tor port must be a number.', user)
		}
	}
	if tor_enabled && (tor_port < 1 || tor_port > 65535) {
		return s.settings_response(app_uid, .bad_request,
			'Service ${service.name} Tor port must be between 1 and 65535.', user)
	}
	routes := proxy.parse_service_routes(db.Service{
		uid:        service.uid
		name:       service.name
		rolling:    rolling
		http_host:  http_host
		http_port:  http_port
		tcp_routes: tcp_routes
		udp_routes: udp_routes
		https:      https_enabled
	}) or {
		return s.settings_response(app_uid, .bad_request,
			'Service ${service.name}: ${err}', user)
	}
	if rolling && routes.http_host == '' && routes.tcp.len == 0 && routes.udp.len == 0 {
		return s.settings_response(app_uid, .bad_request,
			'Service ${service.name} has rolling release on but no routing configured.',
			user)
	}
	if tor_enabled {
		s.store.ensure_onion_identity(service.uid) or {
			return s.settings_response(app_uid, .internal_server_error,
				'Tor onion identity could not be created.', user)
		}
	}
	s.store.update_service_settings(service.uid, service.image, rolling, http_host,
		http_port, tcp_routes, udp_routes, https_enabled, tor_enabled, tor_port) or {
		return s.settings_response(app_uid, .internal_server_error,
			'Could not save the service settings.', user)
	}
	return redirect('/apps/' + app_uid + '/settings')
}

fn (mut s Server) app_post(req http.Request, rest string, user db.User) http.Response {
	parts := rest.split('/')
	if parts.len == 2 && parts[0] != '' && parts[1] == 'services' {
		return s.create_service(req, parts[0], user)
	}
	if parts.len == 2 && parts[0] != '' && parts[1] == 'settings' {
		return s.save_settings(req, parts[0], user)
	}
	if parts.len == 2 && parts[0] != '' && parts[1] == 'environment' {
		return s.save_environment(req, parts[0], user)
	}
	if parts.len == 3 && parts[0] != '' && parts[1] == 'environment' && parts[2] == 'upload' {
		return s.upload_environment(req, parts[0], user)
	}
	if parts.len == 3 && parts[0] != '' && parts[1] == 'environment' && parts[2] == 'variable' {
		return s.update_environment_variable(req, parts[0], user)
	}
	if parts.len == 2 && parts[0] != '' && parts[1] == 'start' {
		return s.app_action(parts[0], .deploy, user)
	}
	if parts.len == 2 && parts[0] != '' && parts[1] == 'stop' {
		return s.app_action(parts[0], .stop, user)
	}
	if parts.len == 2 && parts[0] != '' && parts[1] == 'restart' {
		return s.app_action(parts[0], .restart, user)
	}
	if parts.len == 4 && parts[0] != '' && parts[1] == 'services' && parts[2] != ''
		&& parts[3] == 'deploy' {
		return s.deploy_service(parts[0], parts[2], .deploy, user)
	}
	if parts.len == 4 && parts[0] != '' && parts[1] == 'services' && parts[2] != ''
		&& parts[3] == 'update' {
		return s.deploy_service(parts[0], parts[2], .update, user)
	}
	if parts.len == 4 && parts[0] != '' && parts[1] == 'services' && parts[2] != ''
		&& parts[3] == 'settings' {
		return s.save_service_settings(req, parts[0], parts[2], user)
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
	return html_response(status, render_app(app, services, s.current_states(services, deployments),
		service_error, user.username, s.auth_enabled))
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
