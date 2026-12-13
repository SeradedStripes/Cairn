(function () {
	'use strict';

	const source = document.getElementById('compose-source');
	const linkInput = document.getElementById('compose-url');
	const loadButton = document.getElementById('fetch-compose');
	const linkError = document.getElementById('compose-url-error');
	const container = document.getElementById('detected-services');
	if (!source || !container) {
		return;
	}

	function unquote(value) {
		const text = value.trim();
		if (text.length >= 2) {
			const first = text[0];
			const last = text[text.length - 1];
			if ((first === '"' && last === '"') || (first === '\'' && last === '\'')) {
				return text.slice(1, -1);
			}
		}
		return text;
	}

	// This is a best-effort preview for the toggles.
	// The server re-parses the Compose source on submit and creates a service for every service it finds there.
	function detectServices(text) {
		const services = [];
		let inServices = false;
		let serviceIndent = -1;
		let current = null;
		for (const rawLine of text.split(/\r?\n/)) {
			const line = rawLine.replace(/\t/g, '  ');
			const trimmed = line.trim();
			if (trimmed === '' || trimmed.startsWith('#')) {
				continue;
			}
			const indent = line.length - line.trimStart().length;
			if (indent === 0) {
				inServices = /^services\s*:/.test(trimmed);
				serviceIndent = -1;
				current = null;
				continue;
			}
			if (!inServices || trimmed.startsWith('-')) {
				continue;
			}
			if (serviceIndent === -1) {
				serviceIndent = indent;
			}
			if (indent === serviceIndent) {
				const match = trimmed.match(/^([^:]+?)\s*:(?:\s|$)/);
				if (!match) {
					current = null;
					continue;
				}
				current = { name: unquote(match[1]), image: '' };
				services.push(current);
				continue;
			}
			if (current && !current.image) {
				const match = trimmed.match(/^image\s*:\s*(\S.*?)\s*$/);
				if (match) {
					current.image = unquote(match[1].split(/\s+#/)[0]);
				}
			}
		}
		return services;
	}

	function checkedServices() {
		const checked = new Set();
		container.querySelectorAll('input[type="checkbox"][data-service]').forEach((input) => {
			if (input.checked) {
				checked.add(input.dataset.service);
			}
		});
		return checked;
	}

	function renderServices(services) {
		const checked = checkedServices();
		container.replaceChildren();
		if (services.length === 0) {
			const note = document.createElement('p');
			note.className = 'meta';
			note.textContent = 'No services detected yet. Paste a Compose file with a services section.';
			container.appendChild(note);
			return;
		}
		for (const service of services) {
			const card = document.createElement('div');
			card.className = 'detected-service';

			const info = document.createElement('div');
			const title = document.createElement('strong');
			title.textContent = service.name;
			const image = document.createElement('span');
			image.className = 'meta';
			image.textContent = service.image ? ' - ' + service.image : ' - no image';
			info.append(title, image);

			const label = document.createElement('label');
			label.className = 'detected-rolling';
			const toggle = document.createElement('input');
			toggle.type = 'checkbox';
			toggle.name = 'rolling_' + service.name;
			toggle.value = '1';
			toggle.dataset.service = service.name;
			toggle.checked = checked.has(service.name);
			label.append(toggle, document.createTextNode(' Rolling release'));
			card.append(info, label);
			container.appendChild(card);
		}
	}

	function refresh() {
		renderServices(detectServices(source.value));
	}

	source.addEventListener('input', refresh);

	if (loadButton && linkInput && linkError) {
		loadButton.addEventListener('click', async () => {
			const url = linkInput.value.trim();
			linkError.textContent = '';
			if (!url) {
				linkError.textContent = 'Paste a Compose link first.';
				return;
			}
			loadButton.disabled = true;
			loadButton.textContent = 'Loading...';
			try {
				const response = await fetch('/apps/fetch-compose', {
					method: 'POST',
					credentials: 'same-origin',
					headers: {
						'Content-Type': 'application/x-www-form-urlencoded',
						Accept: 'text/plain',
					},
					body: new URLSearchParams({ url: url }),
				});
				const text = await response.text();
				if (!response.ok) {
					throw new Error(text.trim() || 'Could not fetch that Compose link.');
				}
				source.value = text;
				refresh();
			} catch (error) {
				linkError.textContent = error && error.message ? error.message : 'Could not fetch that Compose link.';
			} finally {
				loadButton.disabled = false;
				loadButton.textContent = 'Load from link';
			}
		});
	}

	refresh();
})();
