(function () {
	'use strict';

	const mainStorageKey = 'cairn-main-sidebar-collapsed';
	const appStorageKey = 'cairn-app-sidebar-collapsed';

	function stored(key) {
		try {
			return window.localStorage.getItem(key) === '1';
		} catch (_) {
			return false;
		}
	}

	function save(key, collapsed) {
		try {
			window.localStorage.setItem(key, collapsed ? '1' : '0');
		} catch (_) {
			// Storage is unavailable, so the toggle still works for this page.
		}
	}

	const mainToggle = document.querySelector('[data-main-sidebar-toggle]');
	function applyMain(collapsed) {
		document.documentElement.classList.toggle('main-sidebar-collapsed', collapsed);
		if (mainToggle) {
			mainToggle.setAttribute('aria-expanded', String(!collapsed));
			mainToggle.textContent = collapsed ? '›' : '‹';
		}
	}
	applyMain(document.documentElement.classList.contains('main-sidebar-collapsed'));
	if (mainToggle) {
		mainToggle.addEventListener('click', () => {
			const collapsed = !document.documentElement.classList.contains('main-sidebar-collapsed');
			applyMain(collapsed);
			save(mainStorageKey, collapsed);
		});
	}

	const dashboard = document.querySelector('.app-dashboard');
	const appToggle = document.querySelector('[data-app-sidebar-toggle]');
	if (dashboard) {
		function applyApp(collapsed) {
			dashboard.classList.toggle('app-sidebar-collapsed', collapsed);
			document.documentElement.classList.toggle('app-sidebar-collapsed', collapsed);
			if (appToggle) {
				appToggle.setAttribute('aria-expanded', String(!collapsed));
				appToggle.textContent = collapsed ? '›' : '‹';
			}
		}
		applyApp(stored(appStorageKey));
		if (appToggle) {
			appToggle.addEventListener('click', () => {
				const collapsed = !dashboard.classList.contains('app-sidebar-collapsed');
				applyApp(collapsed);
				save(appStorageKey, collapsed);
			});
		}
	}
})();
