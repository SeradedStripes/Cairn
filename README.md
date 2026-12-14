# Cairn

Cairn is a self-hosted web app for deploying and managing applications on a containerd server.
It uses `nerdctl` and standard Compose files to run and update applications.

## Status

[![CI](https://github.com/SeradedStripes/Cairn/actions/workflows/ci.yml/badge.svg)](https://github.com/SeradedStripes/Cairn/actions/workflows/ci.yml)

Cairn is in early development but is production usable for single-server deployments.  
The core install, app deployment, authentication, and HTTP rolling-update workflows are implemented.
Expect rough edges and breaking changes while the project matures.
Multi-server cluster management is not available yet.

## What it does

- Manage Compose applications and their services from a web interface.
- Deploy service images through the host's containerd and nerdctl installation.
- Perform rolling updates for supported HTTP services through Traefik.
- Keep Traefik and application containers running independently of Cairn.

Rolling updates require a Traefik router rule and a backend port for the service.
Other workloads can be deployed without rolling updates.

## Install

The host must have Linux amd64, containerd, nerdctl with Compose support, and CNI plugins.
The installer does not install containerd or nerdctl.

Clone the repository and run the installer:

```sh
sudo ./scripts/install.sh
```

The web panel listens on port `8080` by default.
Open `http://<server-ip>:8080` and create the first administrator through the setup page.

See [deploy/README.md](deploy/README.md) for host setup, image publishing, and installation details.

## License

Cairn is licensed under Apache 2.0.
See [LICENSE.md](LICENSE.md) for details.
