# Cairn

Self-hosted web app for deploying and managing applications on a containerd server.
Uses `nerdctl` and standard Compose files.

## Status

Early development, production usable for single-server deployments.

## Features

- Manage Compose apps and services from a web interface.
- Deploy service images through the host's containerd and nerdctl.
- Rolling updates for services through Traefik.
- Traefik and app containers keep running independently of Cairn.
- Optional Tor onion services per service, with persistent identities stored in the database.

## Tor onion services

- Enable Tor per service in app Settings and set the Tor port the service listens on.
- The onion hostname is shown in the service Settings table and editor.
- Cairn runs a `cairn-tor` container only while at least one service has Tor enabled.
- Disabling Tor on the last service stops the Tor container.
- The onion private key is stored in the database and is never regenerated for a service.
- The same hostname therefore survives redeployments, restarts, and Cairn updates.
- Database backups contain the onion private keys in plaintext.
- Protect database backups like any other secret and restore them to recover an onion identity.
- Cairn adds missing config keys with their defaults on startup, so existing installs gain new options without reinstalling.

## Install

Requirements: Linux amd64, containerd, nerdctl with Compose support, CNI plugins.
The installer does not install containerd or nerdctl.

```sh
curl -fsSL https://raw.githubusercontent.com/SeradedStripes/Cairn/main/scripts/install.sh | sudo sh
```

- The web panel listens on port `8080` by default.
- Create the first administrator through the setup page.
- See [deploy/README.md](deploy/README.md) for host setup, image publishing, and install options.

## License

Apache 2.0 - see [LICENSE.md](LICENSE.md).
