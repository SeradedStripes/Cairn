module db

import strings

const migrations_table = "CREATE TABLE IF NOT EXISTS schema_migrations (
	version INTEGER PRIMARY KEY,
	applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
)"

struct Migration {
	version int
	name    string
	source  string
}

fn migrations() []Migration {
	return [
		Migration{
			version: 1
			name:    'initial'
			source:  $embed_file('migrations/0001_initial.sql').to_string()
		},
		Migration{
			version: 2
			name:    'auth'
			source:  $embed_file('migrations/0002_auth.sql').to_string()
		},
		Migration{
			version: 3
			name:    'app_description'
			source:  $embed_file('migrations/0003_app_description.sql').to_string()
		},
		Migration{
			version: 4
			name:    'service_routing'
			source:  $embed_file('migrations/0004_service_routing.sql').to_string()
		},
		Migration{
			version: 5
			name:    'app_env'
			source:  $embed_file('migrations/0005_app_env.sql').to_string()
		},
		Migration{
			version: 6
			name:    'service_https'
			source:  $embed_file('migrations/0006_https.sql').to_string()
		},
		Migration{
			version: 7
			name:    'traefik_entrypoints'
			source:  $embed_file('migrations/0007_traefik_entrypoints.sql').to_string()
		},
		Migration{
			version: 8
			name:    'network_samples'
			source:  $embed_file('migrations/0008_network_samples.sql').to_string()
		},
		Migration{
			version: 9
			name:    'history_samples'
			source:  $embed_file('migrations/0009_history_samples.sql').to_string()
		},
		Migration{
			version: 10
			name:    'api_tokens'
			source:  $embed_file('migrations/0010_api_tokens.sql').to_string()
		},
		Migration{
			version: 11
			name:    'tor'
			source:  $embed_file('migrations/0011_tor.sql').to_string()
		},
	]
}

// split_sql_statements splits a migration into statements.
// It ignores semicolons inside strings and comments.
fn split_sql_statements(source string) []string {
	mut statements := []string{}
	mut current := strings.new_builder(source.len)
	mut in_string := false
	mut in_line_comment := false
	mut in_block_comment := false
	mut i := 0
	for i < source.len {
		ch := source[i]
		next := if i + 1 < source.len { source[i + 1] } else { u8(0) }
		if in_line_comment {
			if ch == `\n` {
				in_line_comment = false
				current.write_u8(ch)
			}
			i++
			continue
		}
		if in_block_comment {
			if ch == `*` && next == `/` {
				in_block_comment = false
				i += 2
			} else {
				i++
			}
			continue
		}
		if in_string {
			current.write_u8(ch)
			if ch == `'` {
				if next == `'` {
					current.write_u8(next)
					i += 2
					continue
				}
				in_string = false
			}
			i++
			continue
		}
		if ch == `-` && next == `-` {
			in_line_comment = true
			i += 2
			continue
		}
		if ch == `/` && next == `*` {
			in_block_comment = true
			i += 2
			continue
		}
		if ch == `'` {
			in_string = true
			current.write_u8(ch)
			i++
			continue
		}
		if ch == `;` {
			sql_text := current.str().trim_space()
			if sql_text != '' {
				statements << sql_text
			}
			current = strings.new_builder(source.len)
			i++
			continue
		}
		current.write_u8(ch)
		i++
	}
	sql_text := current.str().trim_space()
	if sql_text != '' {
		statements << sql_text
	}
	return statements
}
