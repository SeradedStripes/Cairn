# Web

The web module serves server-rendered HTML over `net.http`.
HTML and CSS live in `html/` and `css/` and are embedded into the binary with `$embed_file`.

## Files

- `web.v`: server setup, routing, landing page, and shared responses.
- `auth.v`: web login, logout, and session lookup.
- `setup.v`: first-run administrator setup.
- `assets.v`: embedded templates, stylesheet, rendering, and escaping.

## Routes

- `GET /`: signed-in landing page.
- `GET /setup`: first-run administrator setup.
- `POST /setup`: creates the administrator and signs in.
- `GET /login`: sign-in form.
- `POST /login`: verifies credentials and sets the session cookie.
- `POST /logout`: deletes the session and clears the cookie.
- `GET /style.css`: embedded stylesheet.

## Configuration

Set `web_addr` in the config file or `CAIRN_WEB_ADDR` to change the listen address.
The default is `:8080`.
The server only starts when the `auth` feature flag is set, until the rest of the UI lands.

## Tests

`web_test.v` drives the handler directly with synthetic requests and an in-memory auth store.
