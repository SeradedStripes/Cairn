module db

import x.json2

pub enum DeploymentStatus {
	pending
	running
	succeeded
	failed
}

pub enum DeploymentAction {
	deploy
	stop
	restart
	update
}

pub struct App {
pub:
	uid         string
	name        string
	description string
	compose     string
	env         string
	created_at  string
	updated_at  string
}

// NewService is a service created together with its app.
pub struct NewService {
pub:
	name    string
	image   string
	rolling bool
}

pub struct Service {
pub:
	uid           string
	app_uid       string
	name          string
	image         string
	rolling       bool
	desired_state string
	created_at    string
	updated_at    string
	http_host     string
	http_port     int
	tcp_routes    string
	udp_routes    string
	https         bool
	tor_enabled   bool
	// onion_host is populated from onion_identities when present.
	onion_host string
}

pub struct Deployment {
pub:
	uid         string
	app_uid     string
	service_uid string
	image       string
	status      DeploymentStatus
	error       string
	created_at  string
	finished_at string
	action      DeploymentAction = .deploy
	// env is an in-memory snapshot of the app env text for this deployment.
	// It is not stored in the deployments table.
	env string
	// acme_enabled is an in-memory snapshot of whether a
	// Let's Encrypt email is configured for this deployment.
	acme_enabled bool
}

// create_app_with_services inserts an app and its services in one transaction.
// Services start stopped so creating an app never starts anything.
pub fn (mut c Client) create_app_with_services(name string, description string, compose string, services []NewService) !string {
	uid := new_uid()!
	mut batch := [][]json2.Any{}
	batch << statement('INSERT INTO apps (uid, name, description, compose) VALUES (?, ?, ?, ?)', [
		Param(uid),
		Param(name),
		Param(description),
		Param(compose),
	])
	for service in services {
		service_uid := new_uid()!
		batch << statement('INSERT INTO services (uid, app_uid, name, image, rolling, desired_state) VALUES (?, ?, ?, ?, ?, ?)',
			[
				Param(service_uid),
				Param(uid),
				Param(service.name),
				Param(service.image),
				Param(service.rolling),
				Param('stopped'),
			])
	}
	results := c.execute_batch(batch, true)!
	if results.len != batch.len {
		return error('create app returned ${results.len} results, expected ${batch.len}')
	}
	for result in results {
		if result.rows_affected != 1 {
			return error('create app affected ${result.rows_affected} rows, expected 1')
		}
	}
	return uid
}

pub fn (c Client) app_by_uid(uid string) !App {
	rows := c.query('SELECT uid, name, description, compose, created_at, updated_at, env FROM apps WHERE uid = ?',
		[
			Param(uid),
		])!
	if rows.values.len == 0 {
		return error('app not found: ${uid}')
	}
	return app_from_row(rows.values[0])
}

pub fn (c Client) app_by_name(name string) !App {
	rows := c.query('SELECT uid, name, description, compose, created_at, updated_at, env FROM apps WHERE name = ?',
		[
			Param(name),
		])!
	if rows.values.len == 0 {
		return error('app not found: ${name}')
	}
	return app_from_row(rows.values[0])
}

pub fn (c Client) apps() ![]App {
	rows := c.query('SELECT uid, name, description, compose, created_at, updated_at, env FROM apps ORDER BY name',
		[])!
	mut apps := []App{cap: rows.values.len}
	for row in rows.values {
		apps << app_from_row(row)!
	}
	return apps
}

pub fn (mut c Client) create_service(app_uid string, name string, image string, rolling bool) !string {
	uid := new_uid()!
	results := c.execute('INSERT INTO services (uid, app_uid, name, image, rolling, desired_state) VALUES (?, ?, ?, ?, ?, ?)',
		[
			Param(uid),
			Param(app_uid),
			Param(name),
			Param(image),
			Param(rolling),
			Param('stopped'),
		])!
	expect_one_affected(results, 'create service')!
	return uid
}

pub fn (mut c Client) update_app(uid string, name string, description string, compose string) ! {
	results := c.execute("UPDATE apps SET name = ?, description = ?, compose = ?, updated_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')) WHERE uid = ?",
		[
			Param(name),
			Param(description),
			Param(compose),
			Param(uid),
		])!
	expect_one_affected(results, 'update app')!
}

pub fn (mut c Client) update_app_env(uid string, env string) ! {
	results := c.execute("UPDATE apps SET env = ?, updated_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')) WHERE uid = ?",
		[
			Param(env),
			Param(uid),
		])!
	expect_one_affected(results, 'update app env')!
}

pub fn (mut c Client) update_service_settings(uid string, image string, rolling bool, http_host string, http_port int, tcp_routes string, udp_routes string, https_enabled bool, tor_enabled bool) ! {
	results := c.execute("UPDATE services SET image = ?, rolling = ?, http_host = ?, http_port = ?, tcp_routes = ?, udp_routes = ?, https = ?, tor_enabled = ?, updated_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')) WHERE uid = ?",
		[
			Param(image),
			Param(rolling),
			Param(http_host),
			Param(http_port),
			Param(tcp_routes),
			Param(udp_routes),
			Param(https_enabled),
			Param(tor_enabled),
			Param(uid),
		])!
	expect_one_affected(results, 'update service')!
}

pub fn (mut c Client) set_service_desired_state(uid string, desired_state string) ! {
	results := c.execute("UPDATE services SET desired_state = ?, updated_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')) WHERE uid = ?",
		[
			Param(desired_state),
			Param(uid),
		])!
	expect_one_affected(results, 'set service desired state')!
}

pub fn (c Client) service_by_uid(uid string) !Service {
	rows := c.query("SELECT s.uid, s.app_uid, s.name, s.image, s.rolling, s.desired_state, s.created_at, s.updated_at, s.http_host, s.http_port, s.tcp_routes, s.udp_routes, s.https, s.tor_enabled, COALESCE(o.hostname, '')
		FROM services s LEFT JOIN onion_identities o ON o.service_uid = s.uid WHERE s.uid = ?",
		[Param(uid)])!
	if rows.values.len == 0 {
		return error('service not found: ${uid}')
	}
	return service_from_row(rows.values[0])
}

pub fn (c Client) services(app_uid string) ![]Service {
	rows := c.query("SELECT s.uid, s.app_uid, s.name, s.image, s.rolling, s.desired_state, s.created_at, s.updated_at, s.http_host, s.http_port, s.tcp_routes, s.udp_routes, s.https, s.tor_enabled, COALESCE(o.hostname, '')
		FROM services s LEFT JOIN onion_identities o ON o.service_uid = s.uid WHERE s.app_uid = ? ORDER BY s.name",
		[Param(app_uid)])!
	mut services := []Service{cap: rows.values.len}
	for row in rows.values {
		services << service_from_row(row)!
	}
	return services
}

pub fn (c Client) all_services() ![]Service {
	rows := c.query("SELECT s.uid, s.app_uid, s.name, s.image, s.rolling, s.desired_state, s.created_at, s.updated_at, s.http_host, s.http_port, s.tcp_routes, s.udp_routes, s.https, s.tor_enabled, COALESCE(o.hostname, '')
		FROM services s LEFT JOIN onion_identities o ON o.service_uid = s.uid ORDER BY s.app_uid, s.name",
		[])!
	mut services := []Service{cap: rows.values.len}
	for row in rows.values {
		services << service_from_row(row)!
	}
	return services
}

pub fn (mut c Client) create_deployment(app_uid string, service_uid string, image string, action DeploymentAction) !string {
	uid := new_uid()!
	results := c.execute('INSERT INTO deployments (uid, app_uid, service_uid, image, action) VALUES (?, ?, ?, ?, ?)',
		[
			Param(uid),
			Param(app_uid),
			Param(service_uid),
			Param(image),
			Param(action.str()),
		])!
	expect_one_affected(results, 'create deployment')!
	return uid
}

pub fn (c Client) pending_deployments(limit int) ![]Deployment {
	if limit <= 0 {
		return error('limit must be positive')
	}
	rows := c.query("SELECT uid, app_uid, service_uid, image, status, error, created_at, finished_at, action
		FROM deployments WHERE status = 'pending' ORDER BY rowid LIMIT ?",
		[Param(limit)])!
	mut deployments := []Deployment{cap: rows.values.len}
	for row in rows.values {
		deployments << deployment_from_row(row)!
	}
	return deployments
}

// active_deployment_service_uids returns services with a pending or running deployment.
pub fn (c Client) active_deployment_service_uids() !map[string]bool {
	rows := c.query("SELECT service_uid FROM deployments WHERE status IN ('pending', 'running')", [])!
	mut active := map[string]bool{}
	for row in rows.values {
		if row.len > 0 {
			active[text(row[0])] = true
		}
	}
	return active
}

// fail_stale_running_deployments marks interrupted running deployments as failed.
// Call this once at startup before workers begin.
pub fn (mut c Client) fail_stale_running_deployments() !int {
	results := c.execute("UPDATE deployments SET status = 'failed', error = ?, finished_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')) WHERE status = 'running'",
		[Param('interrupted by restart')])!
	if results.len != 1 {
		return error('fail stale deployments returned ${results.len} results, expected 1')
	}
	return int(results[0].rows_affected)
}

// start_deployment atomically claims a pending deployment for one worker.
pub fn (mut c Client) start_deployment(uid string) !bool {
	results := c.execute("UPDATE deployments SET status = 'running' WHERE uid = ? AND status = 'pending'",
		[
			Param(uid),
		])!
	if results.len != 1 {
		return error('start deployment returned ${results.len} results, expected 1')
	}
	return results[0].rows_affected == 1
}

pub fn (mut c Client) finish_deployment(uid string, status DeploymentStatus, message string) ! {
	if status !in [.succeeded, .failed] {
		return error('deployment can only finish as succeeded or failed')
	}
	results := c.execute("UPDATE deployments SET status = ?, error = ?, finished_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
		WHERE uid = ?",
		[Param(status.str()), Param(message), Param(uid)])!
	expect_one_affected(results, 'finish deployment')!
}

pub fn (c Client) deployments(app_uid string) ![]Deployment {
	rows := c.query('SELECT uid, app_uid, service_uid, image, status, error, created_at, finished_at, action
		FROM deployments WHERE app_uid = ? ORDER BY rowid DESC',
		[Param(app_uid)])!
	mut deployments := []Deployment{cap: rows.values.len}
	for row in rows.values {
		deployments << deployment_from_row(row)!
	}
	return deployments
}

fn expect_one_affected(results []ExecResult, action string) ! {
	if results.len != 1 {
		return error('${action} returned ${results.len} results, expected 1')
	}
	if results[0].rows_affected != 1 {
		return error('${action} affected ${results[0].rows_affected} rows, expected 1')
	}
}

fn app_from_row(row []json2.Any) !App {
	if row.len != 7 {
		return error('app row has ${row.len} columns, expected 7')
	}
	return App{
		uid:         text(row[0])
		name:        text(row[1])
		description: text(row[2])
		compose:     text(row[3])
		created_at:  text(row[4])
		updated_at:  text(row[5])
		env:         text(row[6])
	}
}

fn service_from_row(row []json2.Any) !Service {
	if row.len != 15 {
		return error('service row has ${row.len} columns, expected 15')
	}
	return Service{
		uid:           text(row[0])
		app_uid:       text(row[1])
		name:          text(row[2])
		image:         text(row[3])
		rolling:       row[4].int() != 0
		desired_state: text(row[5])
		created_at:    text(row[6])
		updated_at:    text(row[7])
		http_host:     text(row[8])
		http_port:     row[9].int()
		tcp_routes:    text(row[10])
		udp_routes:    text(row[11])
		https:         row[12].int() != 0
		tor_enabled:   row[13].int() != 0
		onion_host:    text(row[14])
	}
}

fn deployment_from_row(row []json2.Any) !Deployment {
	if row.len != 9 {
		return error('deployment row has ${row.len} columns, expected 9')
	}
	return Deployment{
		uid:         text(row[0])
		app_uid:     text(row[1])
		service_uid: text(row[2])
		image:       text(row[3])
		status:      deployment_status(text(row[4]))!
		error:       text(row[5])
		created_at:  text(row[6])
		finished_at: text(row[7])
		action:      deployment_action(text(row[8]))!
	}
}

fn deployment_status(value string) !DeploymentStatus {
	return match value {
		'pending' { .pending }
		'running' { .running }
		'succeeded' { .succeeded }
		'failed' { .failed }
		else { return error('unknown deployment status: ${value}') }
	}
}

fn deployment_action(value string) !DeploymentAction {
	return match value {
		'deploy' { .deploy }
		'stop' { .stop }
		'restart' { .restart }
		'update' { .update }
		else { return error('unknown deployment action: ${value}') }
	}
}

pub struct TraefikEntrypoint {
pub:
	name    string
	address string
}

pub fn (c Client) get_setting(key string) !string {
	rows := c.query('SELECT value FROM settings WHERE key = ?', [Param(key)])!
	if rows.values.len == 0 {
		return ''
	}
	return text(rows.values[0][0])
}

pub fn (mut c Client) set_setting(key string, value string) ! {
	results := c.execute('INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
		[
			Param(key),
			Param(value),
		])!
	expect_one_affected(results, 'set setting')!
}

pub fn (c Client) traefik_entrypoints() ![]TraefikEntrypoint {
	rows := c.query('SELECT name, address FROM traefik_entrypoints ORDER BY name', [])!
	mut entrypoints := []TraefikEntrypoint{cap: rows.values.len}
	for row in rows.values {
		if row.len != 2 {
			return error('entrypoint row has ${row.len} columns, expected 2')
		}
		entrypoints << TraefikEntrypoint{
			name:    text(row[0])
			address: text(row[1])
		}
	}
	return entrypoints
}

pub fn (mut c Client) upsert_traefik_entrypoint(name string, address string) ! {
	results := c.execute("INSERT INTO traefik_entrypoints (name, address) VALUES (?, ?) ON CONFLICT(name) DO UPDATE SET address = excluded.address, updated_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))",
		[
			Param(name),
			Param(address),
		])!
	expect_one_affected(results, 'save entrypoint')!
}

pub fn (mut c Client) delete_traefik_entrypoint(name string) ! {
	c.execute('DELETE FROM traefik_entrypoints WHERE name = ?', [Param(name)])!
}

fn text(value json2.Any) string {
	return match value {
		string { value }
		json2.Null { '' }
		else { value.str() }
	}
}
