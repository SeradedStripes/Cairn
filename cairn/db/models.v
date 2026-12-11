module db

import x.json2

pub enum DeploymentStatus {
	pending
	running
	succeeded
	failed
}

pub struct App {
pub:
	id         int
	name       string
	compose    string
	created_at string
	updated_at string
}

pub struct Service {
pub:
	id            int
	app_id        int
	name          string
	image         string
	rolling       bool
	desired_state string
	created_at    string
	updated_at    string
}

pub struct Deployment {
pub:
	id          int
	app_id      int
	service_id  int
	image       string
	status      DeploymentStatus
	error       string
	created_at  string
	finished_at string
}

pub fn (c Client) create_app(name string, compose string) !int {
	results := c.execute('INSERT INTO apps (name, compose) VALUES (?, ?)', [
		Param(name),
		Param(compose),
	])!
	return last_insert_id(results, 'create app')
}

pub fn (c Client) app_by_name(name string) !App {
	rows := c.query('SELECT id, name, compose, created_at, updated_at FROM apps WHERE name = ?',
		[
		Param(name),
	])!
	if rows.values.len == 0 {
		return error('app not found: ${name}')
	}
	return app_from_row(rows.values[0])
}

pub fn (c Client) apps() ![]App {
	rows := c.query('SELECT id, name, compose, created_at, updated_at FROM apps ORDER BY name',
		[])!
	mut apps := []App{cap: rows.values.len}
	for row in rows.values {
		apps << app_from_row(row)!
	}
	return apps
}

pub fn (c Client) create_service(app_id int, name string, image string, rolling bool) !int {
	results := c.execute('INSERT INTO services (app_id, name, image, rolling) VALUES (?, ?, ?, ?)',
		[
		Param(app_id),
		Param(name),
		Param(image),
		Param(rolling),
	])!
	return last_insert_id(results, 'create service')
}

pub fn (c Client) service_by_name(app_id int, name string) !Service {
	rows := c.query('SELECT id, app_id, name, image, rolling, desired_state, created_at, updated_at
		FROM services WHERE app_id = ? AND name = ?',
		[Param(app_id), Param(name)])!
	if rows.values.len == 0 {
		return error('service not found: ${name}')
	}
	return service_from_row(rows.values[0])
}

pub fn (c Client) services(app_id int) ![]Service {
	rows := c.query('SELECT id, app_id, name, image, rolling, desired_state, created_at, updated_at
		FROM services WHERE app_id = ? ORDER BY name',
		[Param(app_id)])!
	mut services := []Service{cap: rows.values.len}
	for row in rows.values {
		services << service_from_row(row)!
	}
	return services
}

pub fn (c Client) create_deployment(app_id int, service_id int, image string) !int {
	results := c.execute('INSERT INTO deployments (app_id, service_id, image) VALUES (?, ?, ?)',
		[
		Param(app_id),
		Param(service_id),
		Param(image),
	])!
	return last_insert_id(results, 'create deployment')
}

pub fn (c Client) start_deployment(id int) ! {
	results := c.execute("UPDATE deployments SET status = 'running' WHERE id = ?", [
		Param(id),
	])!
	expect_one_affected(results, 'start deployment')!
}

pub fn (c Client) finish_deployment(id int, status DeploymentStatus, message string) ! {
	if status !in [.succeeded, .failed] {
		return error('deployment can only finish as succeeded or failed')
	}
	results := c.execute("UPDATE deployments SET status = ?, error = ?, finished_at = (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
		WHERE id = ?",
		[Param(status.str()), Param(message), Param(id)])!
	expect_one_affected(results, 'finish deployment')!
}

pub fn (c Client) deployments(app_id int) ![]Deployment {
	rows := c.query('SELECT id, app_id, service_id, image, status, error, created_at, finished_at
		FROM deployments WHERE app_id = ? ORDER BY id DESC',
		[Param(app_id)])!
	mut deployments := []Deployment{cap: rows.values.len}
	for row in rows.values {
		deployments << deployment_from_row(row)!
	}
	return deployments
}

fn last_insert_id(results []ExecResult, action string) !int {
	if results.len != 1 {
		return error('${action} returned ${results.len} results, expected 1')
	}
	return int(results[0].last_insert_id)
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
	if row.len != 5 {
		return error('app row has ${row.len} columns, expected 5')
	}
	return App{
		id:         row[0].int()
		name:       text(row[1])
		compose:    text(row[2])
		created_at: text(row[3])
		updated_at: text(row[4])
	}
}

fn service_from_row(row []json2.Any) !Service {
	if row.len != 8 {
		return error('service row has ${row.len} columns, expected 8')
	}
	return Service{
		id:            row[0].int()
		app_id:        row[1].int()
		name:          text(row[2])
		image:         text(row[3])
		rolling:       row[4].int() != 0
		desired_state: text(row[5])
		created_at:    text(row[6])
		updated_at:    text(row[7])
	}
}

fn deployment_from_row(row []json2.Any) !Deployment {
	if row.len != 8 {
		return error('deployment row has ${row.len} columns, expected 8')
	}
	return Deployment{
		id:          row[0].int()
		app_id:      row[1].int()
		service_id:  row[2].int()
		image:       text(row[3])
		status:      deployment_status(text(row[4]))!
		error:       text(row[5])
		created_at:  text(row[6])
		finished_at: text(row[7])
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

fn text(value json2.Any) string {
	return match value {
		string { value }
		json2.Null { '' }
		else { value.str() }
	}
}
