module web

// icon returns an embedded SVG asset by name.
pub fn icon(name string) string {
	return match name {
		'access' { $embed_file('assets/access.svg').to_string() }
		'api' { $embed_file('assets/api.svg').to_string() }
		'apps' { $embed_file('assets/apps.svg').to_string() }
		'deployments' { $embed_file('assets/deployments.svg').to_string() }
		'environment' { $embed_file('assets/environment.svg').to_string() }
		'flipper' { $embed_file('assets/flipper.svg').to_string() }
		'metrics' { $embed_file('assets/metrics.svg').to_string() }
		'network' { $embed_file('assets/network.svg').to_string() }
		'overview' { $embed_file('assets/overview.svg').to_string() }
		'registry' { $embed_file('assets/registry.svg').to_string() }
		'resources' { $embed_file('assets/resources.svg').to_string() }
		'routing' { $embed_file('assets/routing.svg').to_string() }
		'server' { $embed_file('assets/server.svg').to_string() }
		'settings' { $embed_file('assets/settings.svg').to_string() }
		'storage' { $embed_file('assets/storage.svg').to_string() }
		else { '' }
	}
}

// render_icons replaces {{icon_<name>}} placeholders with embedded SVGs.
fn render_icons(template string) string {
	mut output := template
	for {
		start := output.index('{{icon_') or { break }
		end_rel := output[start..].index('}}') or { break }
		end := start + end_rel
		name := output[start + 7..end]
		output = output[..start] + icon(name) + output[end + 2..]
	}
	return output
}
