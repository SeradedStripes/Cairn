# Web

The web module serves server-rendered HTML over `net.http`.

## Routes

- `GET /`: signed-in landing page.
- `GET /setup`: first-run administrator setup.
- `POST /setup`: creates the administrator and signs in.
- `GET /login`: sign-in form.
- `POST /login`: verifies credentials and sets the session cookie.
- `POST /logout`: deletes the session and clears the cookie.

## Configuration

Set `web_addr` in the config file or `CAIRN_WEB_ADDR` to change the listen address.
The default is `:8080`.
The server only starts when the `auth` feature flag is set, until the rest of the UI lands.

## Tests

`web_test.v` drives the handler directly with synthetic requests and an in-memory auth store.
