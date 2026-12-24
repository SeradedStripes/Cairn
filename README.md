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
