FROM ubuntu:24.04 AS rqlite

ARG TARGETARCH
ARG RQLITE_VERSION=10.10.0
ARG RQLITE_SHA256=e213f94be7a6740f8f2f4375c23e8b2dcf4d92f22aaf4fc9b01ef3cea50358b0

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates curl tar \
	&& rm -rf /var/lib/apt/lists/*

RUN mkdir -p /tmp/rqlite \
	&& curl -fsSL -o /tmp/rqlite.tar.gz "https://github.com/rqlite/rqlite/releases/download/v${RQLITE_VERSION}/rqlite-v${RQLITE_VERSION}-linux-${TARGETARCH}.tar.gz" \
	&& echo "${RQLITE_SHA256}  /tmp/rqlite.tar.gz" | sha256sum -c - \
	&& tar -xzf /tmp/rqlite.tar.gz --strip-components=1 -C /tmp/rqlite \
	&& test -x /tmp/rqlite/rqlited

FROM ubuntu:24.04

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates curl \
	&& rm -rf /var/lib/apt/lists/* \
	&& mkdir -p /etc/cairn /var/lib/cairn

COPY dist/cairn /usr/local/bin/cairn
COPY --from=rqlite /tmp/rqlite/rqlited /usr/local/bin/rqlited
COPY docker/cairn/entrypoint.sh /usr/local/bin/cairn-entrypoint

RUN chmod 0755 /usr/local/bin/cairn /usr/local/bin/rqlited /usr/local/bin/cairn-entrypoint

ENV CAIRN_CONFIG=/etc/cairn/config.json

EXPOSE 8080
VOLUME ["/var/lib/cairn"]
ENTRYPOINT ["/usr/local/bin/cairn-entrypoint"]

HEALTHCHECK --interval=10s --timeout=3s --start-period=30s --retries=6 \
	CMD curl -fsS http://127.0.0.1:8080/ >/dev/null || exit 1
