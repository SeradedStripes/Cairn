# Web

- Server-rendered HTML over `net.http`.
- Templates, CSS, and scripts are embedded with `$embed_file` (`html/`, `css/`, `js/`).

## Files

- `web.v` - server, routing, shared responses.
- `auth.v` - login, logout, sessions.
- `setup.v` - first-run administrator setup.
- `write.v` - app/service form handlers and validation.
- `compose.v` - Compose service detection, Compose link fetching.
- `store.v` - DB surface used by the dashboard.
- `assets.v` - templates, rendering, escaping.
- `js/live.js` - `data-live-url` polling.
- `js/new_app.js` - Compose link loading in the new app form.
- `js/sidebar.js` - collapsible sidebars, persisted state.

## Routes

- Apps: `GET /`, `GET|POST /apps`, `POST /apps/fetch-compose`.
- App pages: `GET /apps/<uid>` (+ `deployments`, `settings`, `environment`, `storage`).
- App writes: `POST .../settings`, `.../environment` (+ `/upload`, `/variable`), `.../services`, `.../start|stop|restart`.
- Service writes: `POST /apps/<uid>/services/<uid>/deploy|update`, `POST /apps/<uid>/services/<uid>/settings`.
- Deployments: `GET /deployments`.
- Server: `GET /server`, `GET /server/live`, `POST /server/check-update|update`.
- Server config: `POST /server/letsencrypt-email`, `POST /server/entrypoints` (+ `/delete`), `POST /server/traefik-expose`.
- Metrics: `GET /metrics`, `/metrics/resources`, `/metrics/network`, `/metrics/disk`, each with `?range=` where applicable, plus `/live` fragments for overview, resources, and network.
- Auth: `GET|POST /setup`, `GET|POST /login`, `POST /logout`, `GET /profile`.
- API: `GET /api`, `POST /api/tokens`, `POST /api/tokens/<uid>/permissions|delete`, `POST /api/deploy` (bearer token).
- Assets: `GET /style.css`, `/live.js`, `/new-app.js`, `/sidebar.js`.

## Behavior

- New app = name + optional description + Compose (paste or load from link).
- Services are detected from Compose and created stopped, rolling off.
- Creating an app starts nothing.
- Settings edits name, description, Compose, and per-service image/routing.
- Compose service names must match existing services on save.
- Rolling routing comes from Settings fields, not Compose labels.
- Environment values are masked in the list, visible only in the editor.
- Writes redirect on success, re-render with errors on invalid input.
- Invalid input never reaches the store.
- Only usable lifecycle actions render, on one line.
- Sidebars collapse to icons and remember the choice, including on narrow screens.

## Live regions

- `data-live-url` elements poll via `/live.js`; `data-live-interval` is ms (default 2000).
- Endpoints return inner HTML fragments, not full pages.
- Polling pauses in hidden tabs and resumes on visibility.
- No nested live regions inside fragments.

## Auth

- `flags.auth` on: everything except `/login`, `/setup`, and `/style.css` needs a session.
- `flags.auth` off: dashboard and writes are public; login routes redirect to `/`.
- Server updates stay disabled unless auth is enabled.
- Without auth, run only on a trusted network.

## Templates and config

- `{{placeholders}}` are HTML-escaped; `{{#name}}...{{/name}}` repeats per item.
- Listen address: `web_addr` or `CAIRN_WEB_ADDR` (default `:8080`).
