FROM alpine:3.25.0 AS rqlite

ARG TARGETARCH
ARG RQLITE_VERSION=10.10.0
ARG RQLITE_SHA256=f7491c7f45e67bbfaebae88a96e77e1463346d3688f51ac2f85335525db6cf18

RUN apk add --no-cache ca-certificates curl tar

RUN mkdir -p /tmp/rqlite \
	&& curl -fsSL -o /tmp/rqlite.tar.gz "https://github.com/rqlite/rqlite/releases/download/v${RQLITE_VERSION}/rqlite-v${RQLITE_VERSION}-linux-${TARGETARCH}-musl.tar.gz" \
	&& echo "${RQLITE_SHA256}  /tmp/rqlite.tar.gz" | sha256sum -c - \
	&& tar -xzf /tmp/rqlite.tar.gz --strip-components=1 -C /tmp/rqlite \
	&& test -x /tmp/rqlite/rqlited

FROM alpine:3.25.0 AS nerdctl

ARG NERDCTL_VERSION=2.4.3
ARG NERDCTL_SHA256=d1a82bae6efc4f69bc00e891d958ff7b477b51d4b3c07ea257c00f35acfa1ddd

RUN apk add --no-cache ca-certificates curl tar \
	&& mkdir -p /tmp/nerdctl \
	&& curl -fsSL -o /tmp/nerdctl.tar.gz "https://github.com/containerd/nerdctl/releases/download/v${NERDCTL_VERSION}/nerdctl-${NERDCTL_VERSION}-linux-amd64.tar.gz" \
	&& echo "${NERDCTL_SHA256}  /tmp/nerdctl.tar.gz" | sha256sum -c - \
	&& tar -xzf /tmp/nerdctl.tar.gz -C /tmp/nerdctl nerdctl \
	&& test -x /tmp/nerdctl/nerdctl

FROM alpine:3.25.0

RUN apk add --no-cache ca-certificates curl iptables libgcc \
	&& mkdir -p /etc/cairn /var/lib/cairn

COPY dist/cairn /usr/local/bin/cairn
COPY --from=rqlite /tmp/rqlite/rqlited /usr/local/bin/rqlited
COPY --from=nerdctl /tmp/nerdctl/nerdctl /usr/local/bin/cairn-nerdctl
COPY docker/cairn/entrypoint.sh /usr/local/bin/cairn-entrypoint
COPY docker/cairn/update-helper.sh /usr/local/bin/cairn-update-helper

RUN chmod 0755 /usr/local/bin/cairn /usr/local/bin/rqlited /usr/local/bin/cairn-entrypoint \
	/usr/local/bin/cairn-update-helper /usr/local/bin/cairn-nerdctl

ENV CAIRN_CONFIG=/etc/cairn/config.json

EXPOSE 8080
VOLUME ["/var/lib/cairn"]
ENTRYPOINT ["/usr/local/bin/cairn-entrypoint"]

HEALTHCHECK --interval=10s --timeout=3s --start-period=30s --retries=6 \
	CMD addr="${CAIRN_WEB_ADDR:-:8080}"; curl -fsS "http://127.0.0.1:${addr#:}/" >/dev/null || exit 1
