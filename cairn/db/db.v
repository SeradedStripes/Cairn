module db

import net.http
import x.json2

pub type Param = bool | i64 | int | string

pub struct Client {
pub:
	base_url string
}

pub struct ExecResult {
pub:
	rows_affected i64
	error         string
}

pub struct Rows {
pub:
	columns []string
	types   []string
	values  [][]json2.Any
}

pub fn new(base_url string) Client {
	return Client{
		base_url: base_url
	}
}

// init applies any pending schema migrations.
pub fn (c Client) init() ! {
	c.execute(migrations_table, [])!
	rows := c.query('SELECT version FROM schema_migrations ORDER BY version', [])!
	mut applied := map[int]bool{}
	for row in rows.values {
		if row.len == 0 {
			continue
		}
		applied[row[0].int()] = true
	}
	migration_list := migrations()
	mut previous := 0
	for migration in migration_list {
		if migration.version <= previous {
			return error('migration versions must increase: ${migration.version} after ${previous}')
		}
		previous = migration.version
	}
	for migration in migration_list {
		if applied[migration.version] {
			continue
		}
		statements := split_sql_statements(migration.source)
		if statements.len == 0 {
			return error('migration ${migration.version} (${migration.name}) has no statements')
		}
		mut batch := [][]json2.Any{}
		for query in statements {
			batch << statement(query, [])
		}
		batch << statement('INSERT INTO schema_migrations (version) VALUES (?)', [
			Param(migration.version),
		])
		c.execute_batch(batch, true)!
	}
}

// execute runs a single SQL statement and returns the per-statement results.
pub fn (c Client) execute(query string, params []Param) ![]ExecResult {
	return c.execute_batch([statement(query, params)], false)
}

// query runs a single SQL query and returns the result set.
pub fn (c Client) query(query string, params []Param) !Rows {
	response := http.post_json(c.endpoint('query', false), json2.encode([
		statement(query, params),
	]))!
	return parse_query_response(response.status_code, response.body)
}

fn (c Client) execute_batch(statements [][]json2.Any, transaction bool) ![]ExecResult {
	response := http.post_json(c.endpoint('execute', transaction), json2.encode(statements))!
	return parse_execute_response(response.status_code, response.body)
}

fn (c Client) endpoint(path string, transaction bool) string {
	mut url := '${c.base_url.trim_right('/')}/db/${path}'
	if transaction {
		url += '?transaction=true'
	}
	return url
}

fn statement(query string, params []Param) []json2.Any {
	mut values := []json2.Any{cap: params.len + 1}
	values << json2.Any(query)
	for param in params {
		values << json_param(param)
	}
	return values
}

fn json_param(param Param) json2.Any {
	return match param {
		bool { json2.Any(param) }
		i64 { json2.Any(param) }
		int { json2.Any(param) }
		string { json2.Any(param) }
	}
}

struct ExecResponse {
	results []ExecResult
	error   string
}

fn parse_execute_response(status_code int, body string) ![]ExecResult {
	if status_code != 200 {
		return error('rqlite execute failed (${status_code}): ${body.trim_space()}')
	}
	decoded := json2.decode[ExecResponse](body, json2.DecoderOptions{})!
	if decoded.error != '' {
		return error('rqlite execute failed: ${decoded.error}')
	}
	for result in decoded.results {
		if result.error != '' {
			return error('rqlite execute failed: ${result.error}')
		}
	}
	return decoded.results
}

struct QueryResponse {
	results []QueryResult
	error   string
}

struct QueryResult {
	columns []string
	types   []string
	values  [][]json2.Any
	error   string
}

fn parse_query_response(status_code int, body string) !Rows {
	if status_code != 200 {
		return error('rqlite query failed (${status_code}): ${body.trim_space()}')
	}
	decoded := json2.decode[QueryResponse](body, json2.DecoderOptions{})!
	if decoded.error != '' {
		return error('rqlite query failed: ${decoded.error}')
	}
	if decoded.results.len != 1 {
		return error('rqlite query returned ${decoded.results.len} results, expected 1')
	}
	result := decoded.results[0]
	if result.error != '' {
		return error('rqlite query failed: ${result.error}')
	}
	return Rows{
		columns: result.columns
		types:   result.types
		values:  result.values
	}
}
