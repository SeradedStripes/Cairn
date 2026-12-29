FROM alpine:3.25.0

RUN apk add --no-cache su-exec tor \
	&& mkdir -p /var/lib/cairn-tor/data

COPY entrypoint.sh /usr/local/bin/cairn-tor-entrypoint

RUN chmod 0755 /usr/local/bin/cairn-tor-entrypoint

VOLUME ["/var/lib/cairn-tor"]
ENTRYPOINT ["/usr/local/bin/cairn-tor-entrypoint"]
