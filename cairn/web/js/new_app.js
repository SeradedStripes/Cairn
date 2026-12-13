(function () {
	'use strict';

	const source = document.getElementById('compose-source');
	const linkInput = document.getElementById('compose-url');
	const loadButton = document.getElementById('fetch-compose');
	const linkError = document.getElementById('compose-url-error');
	if (!source || !loadButton || !linkInput || !linkError) {
		return;
	}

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
		} catch (error) {
			linkError.textContent = error && error.message ? error.message : 'Could not fetch that Compose link.';
		} finally {
			loadButton.disabled = false;
			loadButton.textContent = 'Load from link';
		}
	});
})();
