module web

import net.http
import net.urllib
import time
import yaml

const compose_fetch_timeout = 15 * time.second

struct DetectedService {
	name  string
	image string
}

// detect_services parses Compose source and returns its services in name order.
fn detect_services(compose string) ![]DetectedService {
	doc := yaml.parse_text(compose) or {
		return error('Compose is not valid YAML: ${err}')
	}
	root := compose_mapping(doc.root, 'Compose must define at least one service under a services section.')!
	raw_services := root['services'] or {
		return error('Compose must define at least one service under a services section.')
	}
	services_map := compose_mapping(raw_services, 'Compose services must be a mapping of service names.')!
	if services_map.len == 0 {
		return error('Compose must define at least one service under a services section.')
	}
	mut names := services_map.keys()
	names.sort()
	mut detected := []DetectedService{cap: names.len}
	for name in names {
		raw_config := services_map[name] or { yaml.null }
		mut config := map[string]yaml.Any{}
		if raw_config !is yaml.Null {
			config = compose_mapping(raw_config, 'Compose service ${name} must be a mapping.')!
		}
		detected << DetectedService{
			name:  name
			image: compose_scalar(config['image'] or { yaml.null })
		}
	}
	return detected
}

fn compose_mapping(value yaml.Any, message string) !map[string]yaml.Any {
	return match value {
		map[string]yaml.Any { value }
		else { return error(message) }
	}
}

fn compose_scalar(value yaml.Any) string {
	return match value {
		string { value }
		bool { value.str() }
		int { value.str() }
		i64 { value.str() }
		f64 { value.str() }
		u64 { value.str() }
		else { '' }
	}
}

// fetch_compose downloads a Compose file from an http or https link.
fn fetch_compose(raw_url string) !string {
	url := raw_url.trim_space()
	parsed := urllib.parse(url) or {
		return error('Enter a valid http:// or https:// Compose link.')
	}
	if parsed.scheme !in ['http', 'https'] || parsed.host == '' {
		return error('Enter a valid http:// or https:// Compose link.')
	}
	response := http.fetch(
		url:                url
		method:             .get
		read_timeout:       compose_fetch_timeout
		write_timeout:      compose_fetch_timeout
		stop_copying_limit: i64(max_compose_length + 1)
	)!
	if response.status_code != 200 {
		return error('Could not fetch that Compose file (HTTP ${response.status_code}).')
	}
	if response.body.len > max_compose_length {
		return error('That Compose file is too large.')
	}
	return response.body
}
