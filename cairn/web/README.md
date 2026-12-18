# Web

The web module serves server-rendered HTML over `net.http`.
HTML and CSS live in `html/` and `css/`, and client scripts live in `js/`. All are embedded into the binary with `$embed_file`.

## Files

- `web.v`: server setup, routing, dashboard pages, and shared responses.
- `auth.v`: web login, logout, and session lookup.
- `setup.v`: first-run administrator setup.
- `write.v`: app, service, and deployment form handlers with validation.
- `compose.v`: server-side Compose service detection and Compose link fetching.
- `store.v`: the DB surface the dashboard uses.
- `assets.v`: embedded templates, stylesheet, scripts, rendering, and escaping.
- `js/live.js`: client-side polling for elements marked with `data-live-url`.
- `js/new_app.js`: client-side Compose link loading for the new app form.
- `js/sidebar.js`: collapsible main and app sidebars with persisted icon-only state.

## Routes

- `GET /`: app list with service counts.
- `GET /apps/new`: form for a new app.
- `POST /apps`: creates an app plus one stopped service per service detected in its Compose source, then redirects to the app page without starting anything.
- `POST /apps/fetch-compose`: downloads a Compose file from an http or https link and returns it as plain text.
- `GET /apps/<uid>`: app dashboard with lifecycle actions, compose source, and services.
- `GET /apps/<uid>/deployments`: deployment history for the app.
- `GET /apps/<uid>/settings`: app dashboard settings for the app, its Compose source, and per-service rolling routing.
- `POST /apps/<uid>/settings`: saves app fields, Compose source, service images, and per-service rolling routing.
- `GET /apps/<uid>/environment`: upload, view, and edit the app env variables.
- `POST /apps/<uid>/environment`: saves manually edited env content.
- `POST /apps/<uid>/environment/upload`: replaces the env content with an uploaded `.env` file.
- `POST /apps/<uid>/services`: adds a service to the app.
- `POST /apps/<uid>/services/<uid>/deploy`: queues a deployment for the service.
- `POST /apps/<uid>/services/<uid>/update`: pulls the latest image and queues a redeploy of the service.
- `POST /apps/<uid>/start`: queues deploy actions for stopped services.
- `POST /apps/<uid>/stop`: queues stop actions for running services.
- `POST /apps/<uid>/restart`: queues restart actions for running services.
- `GET /deployments`: recent deployments across all apps.
- `GET /server`: current Cairn server version, uptime, CPU average, memory use, and update status.
- `GET /metrics`: server-wide CPU, memory, and GPU overview.
- `GET /metrics/live`: live metrics overview fragment.
- `GET /metrics/resources`: per-app, system, and unmanaged CPU and memory table.
- `GET /metrics/resources/live`: live resource table fragment.
- `GET /metrics/network`: live speeds, range totals, and graphs per app and for the server.
- `GET /metrics/network/live`: live network fragment for the selected range.
- `POST /server/letsencrypt-email`: saves the LetsEncrypt email used for HTTPS certificates.
- `POST /server/entrypoints`: adds or updates a custom Traefik entrypoint by name, port, and protocol.
- `POST /server/entrypoints/delete`: deletes a custom Traefik entrypoint.
- `GET /profile`: signed-in account details with sign out.
- `GET /server/live`: live HTML fragment for the server metrics and update cards.
- `POST /server/check-update`: starts a background check of the configured Cairn image.
- `POST /server/update`: starts a Cairn-only image update when one is available.
- `GET /setup`: first-run administrator setup.
- `POST /setup`: creates the administrator and signs in.
- `GET /login`: sign-in form.
- `POST /login`: verifies credentials and sets the session cookie.
- `POST /logout`: deletes the session and clears the cookie.
- `GET /style.css`: embedded stylesheet.
- `GET /live.js`: embedded live-region polling script.
- `GET /new-app.js`: embedded new app form script.
- `GET /sidebar.js`: embedded sidebar collapse script.

## Live regions

Any element with `data-live-url` is refreshed by `/live.js`.
`data-live-interval` sets the poll interval in milliseconds and defaults to 2000.
The endpoint returns the element's replacement inner HTML, not a full page.
Keep the live element itself in the page and put the changing content inside it.
The script pauses while the tab is hidden and refreshes immediately when it becomes visible.
Polling stops for elements that leave the document.
Fragments should not contain nested live regions.
The Server page uses this for metrics and update status so uptime and check results update without a reload.

## New apps

The new app form takes a name, an optional description, and Compose source.
Compose source can be pasted into the editor or loaded from an http or https link.
The Load from link button posts the link to `POST /apps/fetch-compose` and fills the editor with the response.
The server detects the Compose services on submit and creates them stopped with rolling off.
Configure rolling and routing for them afterwards on the app Settings page.
Creating an app never queues a deployment, so nothing starts until a service is deployed from its app page.

## App dashboard

Every app page uses a second sidebar with Overview, Environment, Deployments, Flipper, Metrics, Storage, and Settings.
Only Overview, Environment, and Settings are implemented.
The other entries render disabled until their pages exist.
Start, Stop, and Restart act on the whole app and queue per-service deployment actions.
Only usable actions render, on one line.
Button availability follows each service's desired state and the server checks it again on submit.
Both sidebars collapse to icon-only mode and remember the choice.
On narrow screens both sidebars stay as icon-only sidebars instead of becoming top bars.
Settings edits the app name, description, and Compose source.
The Compose service names must still match the existing services when saving.
Settings also edits each service's image through the Compose source plus its rolling toggle, HTTPS toggle, and routing fields.
HTTP routing is a host and a container port served on the `web` entrypoint.
TCP and UDP routing are separate `entrypoint:port` line lists.
Rolling routing comes from these stored fields, not from Compose labels.
The Environment page takes a `.env` upload or manual `KEY=value` edits.
Variable values are masked in the list and shown only in the editor.
The updater reconciles entrypoints within seconds of a save, so no request waits on a Traefik restart.

## Writes

Forms submit POST requests and redirect on success so a refresh does not resubmit.
Invalid input re-renders the form with a message and never reaches the store.
Deploying a service inserts a `pending` deployment with the service image.
The updater is responsible for advancing that row through `running`, `succeeded`, or `failed`.
State-changing forms rely on the session cookie's `SameSite=Lax` setting for cross-site protection.

## Auth

The web server always runs.
When `flags.auth` is enabled, all pages except `/login`, `/setup`, and `/style.css` require a session.
When the flag is disabled, the dashboard and write routes are public and login routes redirect to `/`.
Server update actions remain disabled unless authentication is enabled.
Only run without `auth` on a trusted network.

## Templates

`assets.v` supports escaped `{{placeholders}}` and repeated sections using `{{#name}}...{{/name}}`.
Every substituted value is HTML-escaped.
Nav and account fragments are rendered from embedded templates.

## Configuration

Set `web_addr` in the config file or `CAIRN_WEB_ADDR` to change the listen address.
The default is `:8080`.

## Tests

`web_test.v` drives the handler directly with synthetic requests and an in-memory store.
It covers auth, the dashboard, writes, validation, escaping, empty states, and rendering.
