module db

import x.json2

pub struct AppSummary {
pub:
	uid           string
	name          string
	description   string
	compose       string
	created_at    string
	updated_at    string
	service_count int
}

pub struct DeploymentSummary {
pub:
	uid          string
	app_uid      string
	app_name     string
	service_uid  string
	service_name string
	image        string
	status       DeploymentStatus
	error        string
	created_at   string
	finished_at  string
}

pub fn (c Client) app_summaries() ![]AppSummary {
	rows := c.query('SELECT a.uid, a.name, a.description, a.compose, a.created_at, a.updated_at, count(s.uid)
		FROM apps a
		LEFT JOIN services s ON s.app_uid = a.uid
		GROUP BY a.uid
		ORDER BY a.name',
		[])!
	mut summaries := []AppSummary{cap: rows.values.len}
	for row in rows.values {
		summaries << app_summary_from_row(row)!
	}
	return summaries
}

pub fn (c Client) recent_deployments(limit int) ![]DeploymentSummary {
	if limit <= 0 {
		return error('limit must be positive')
	}
	rows := c.query('SELECT d.uid, d.app_uid, a.name, d.service_uid, s.name, d.image, d.status, d.error, d.created_at, d.finished_at
		FROM deployments d
		JOIN apps a ON a.uid = d.app_uid
		JOIN services s ON s.uid = d.service_uid
		ORDER BY d.created_at DESC, d.rowid DESC
		LIMIT ?',
		[Param(limit)])!
	mut deployments := []DeploymentSummary{cap: rows.values.len}
	for row in rows.values {
		deployments << deployment_summary_from_row(row)!
	}
	return deployments
}

fn app_summary_from_row(row []json2.Any) !AppSummary {
	if row.len != 7 {
		return error('app summary row has ${row.len} columns, expected 7')
	}
	return AppSummary{
		uid:           text(row[0])
		name:          text(row[1])
		description:   text(row[2])
		compose:       text(row[3])
		created_at:    text(row[4])
		updated_at:    text(row[5])
		service_count: row[6].int()
	}
}

fn deployment_summary_from_row(row []json2.Any) !DeploymentSummary {
	if row.len != 10 {
		return error('deployment summary row has ${row.len} columns, expected 10')
	}
	return DeploymentSummary{
		uid:          text(row[0])
		app_uid:      text(row[1])
		app_name:     text(row[2])
		service_uid:  text(row[3])
		service_name: text(row[4])
		image:        text(row[5])
		status:       deployment_status(text(row[6]))!
		error:        text(row[7])
		created_at:   text(row[8])
		finished_at:  text(row[9])
	}
}
