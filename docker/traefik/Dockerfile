ARG TRAEFIK_VERSION=3.8.3
FROM traefik:v${TRAEFIK_VERSION}

RUN mkdir -p /etc/traefik/state

COPY traefik.yml /etc/traefik/traefik.yml
