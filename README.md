# Cairn

A simple fleet/singular server deployment management system.

## Overview

Cairn will run in containerd, and manager containerd as well. This will be done using nerdctl.  
Cairn deploys applications using nerdctl via simple shell scripts.

Cairn supports zero downtime deployments (configurable) for all apps, it itself does not support it.  
All infomration is stored in a rqlite db, each instance of Cairn requires one, and it runs in the same container as Cairn itself.  
Multi cluster support is planned.  

You deploy to Cairn using docker compose files, as nerdctl supports it. In the flags of the compose file you can specify things such as "rrd = true", (in env), which is for rolling release deployments, and much more. The rrd variable is per service in a docker compose file.

Cairn builds in a reverse proxy, traefik, which runs on its own in containerd. Traefik support is mostly automated. 
Certain things like deploying using udp/53, tcp/53 or udp/123, will require some manual config, but it is minimal and easy to do.  
A guide for all this will be in docs/GUIDE.md

## Features

- **Lightweight & Self-Contained:** Built in V with server-rendered HTML and an embedded `rqlite` database.
- **Direct `containerd` Orchestration:** Manages containers over the host socket, avoiding heavy daemon overhead.
- **Docker Compose Native:** Deploy single services or multi-service stacks using standard `compose.yml` files.
- **Per-Service Zero-Downtime Deployments:** Configure rolling/blue-green swaps per service using simple `environment` flags (such as `RRD=true`), while stateful or background services can restart in place.
- **Automated Traefik Integration:** Automatically generates and atomically swaps Traefik dynamic routing configs for HTTP/HTTPS services, with straightforward manual configuration support for Layer 4 TCP/UDP workloads (e.g., DNS on `53/tcp` & `53/udp`, NTP on `123/udp`).
- **Fault-Isolated Architecture:** Traefik and deployed applications run as independent sibling containers in `containerd`, if Cairn restarts or goes offline, running services stay unaffected.
- **Fleet & Multi-Cluster Ready:** Designed to manage a single server today, built to scale into multi-node and mutli-cluster fleets.

## First install

See [deploy/README.md](deploy/README.md) for the GitHub Actions image publishing and first-install flow.
Cairn's OCI image bundles a single-node rqlite process and expects the host containerd socket and nerdctl installation to be mounted.

## Stack/Languages

Cairn is written in V, it utilizies embedded shell scripts (.sh files) for all its comamnds that are repeatedly run.  
Other languages such as php, rust, or assembly may be added in future depending on needs.

## License

Apache 2.0, see [LICENSE.md](LICENSE.md) for more details
