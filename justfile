run:
  v -cc gcc run cairn/main.v

# Run the full web UI locally without auth, Traefik, container runtime, or rqlite.
ui:
  mkdir -p /tmp/opencode/cairn-dev
  CAIRN_DEV_UI=1 CAIRN_DATA_DIR=/tmp/opencode/cairn-dev CAIRN_NERDCTL=true v -cc gcc run cairn/main.v

fmt:
  v fmt -w cairn/

build:
  v -cc gcc cairn/main.v

build-oci:
  mkdir -p dist
  v -cc gcc -prod -cflags -static -o dist/cairn cairn/main.v

test:
  v -cc gcc test cairn/
