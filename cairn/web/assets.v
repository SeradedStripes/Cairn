module web

import auth

const layout_template = $embed_file('html/layout.html').to_string()
const index_template = $embed_file('html/index.html').to_string()
const login_template = $embed_file('html/login.html').to_string()
const setup_template = $embed_file('html/setup.html').to_string()
const not_found_template = $embed_file('html/not_found.html').to_string()
const error_template = $embed_file('html/error.html').to_string()
const stylesheet = $embed_file('css/style.css').to_string()

fn render(template string, values map[string]string) string {
	mut output := template
	for key, value in values {
		output = output.replace('{{${key}}}', escape_html(value))
	}
	return output
}

fn render_layout(title string, content string) string {
	return layout_template.replace('{{title}}', escape_html(title)).replace('{{content}}',
		content)
}

fn render_index(username string) string {
	content := render(index_template, {
		'username': username
	})
	return render_layout('Cairn', content)
}

fn render_login(username string, error_message string) string {
	content := render(login_template, {
		'username': username
		'error':    error_message
	})
	return render_layout('Sign in', content)
}

fn render_setup(username string, error_message string) string {
	content := render(setup_template, {
		'username':   username
		'error':      error_message
		'min_length': auth.min_password_length.str()
	})
	return render_layout('Set up Cairn', content)
}

fn render_not_found() string {
	return render_layout('Not found', not_found_template)
}

fn render_error() string {
	return render_layout('Error', error_template)
}

fn escape_html(value string) string {
	return value.replace('&', '&amp;').replace('"', '&quot;').replace("'", '&#39;').replace('<',
		'&lt;').replace('>', '&gt;')
}
