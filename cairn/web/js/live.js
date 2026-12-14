(function () {
	'use strict';

	const regions = new Map();

	async function refresh(element) {
		if (document.hidden) {
			return;
		}
		const region = regions.get(element);
		if (!region) {
			return;
		}
		if (!element.isConnected) {
			clearInterval(region.timer);
			regions.delete(element);
			return;
		}
		if (region.busy) {
			return;
		}
		region.busy = true;
		try {
			const response = await fetch(element.getAttribute('data-live-url'), {
				cache: 'no-store',
				credentials: 'same-origin',
				redirect: 'manual',
				headers: { Accept: 'text/html' },
			});
			if (response.ok) {
				const follow = element.scrollHeight - element.scrollTop - element.clientHeight < 24;
				const openDetails = Array.from(element.querySelectorAll('details'));
				const openIndexes = new Set();
				openDetails.forEach((details, index) => {
					if (details.open) {
						openIndexes.add(index);
					}
				});
				element.innerHTML = await response.text();
				element.querySelectorAll('details').forEach((details, index) => {
					if (openIndexes.has(index)) {
						details.open = true;
					}
				});
				if (follow) {
					element.scrollTop = element.scrollHeight;
				}
			}
		} catch (_) {
			// Keep the last successful content and retry on the next interval.
		} finally {
			region.busy = false;
		}
	}

	function start(element) {
		if (regions.has(element) || !element.getAttribute('data-live-url')) {
			return;
		}
		const interval = Math.max(500, Number(element.getAttribute('data-live-interval')) || 2000);
		const region = {
			busy: false,
			timer: 0,
		};
		regions.set(element, region);
		region.timer = setInterval(() => refresh(element), interval);
		refresh(element);
	}

	function startAll() {
		document.querySelectorAll('[data-live-url]').forEach(start);
	}

	document.addEventListener('visibilitychange', () => {
		if (!document.hidden) {
			regions.forEach((_, element) => refresh(element));
		}
	});

	if (document.readyState === 'loading') {
		document.addEventListener('DOMContentLoaded', startAll);
	} else {
		startAll();
	}
})();
