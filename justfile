run:
  v -cc gcc run cairn/main.v

fmt:
  v fmt -w cairn/

build:
  v -cc gcc cairn/main.v

build-oci:
  mkdir -p dist
  v -cc gcc -prod -cflags -static -o dist/cairn cairn/main.v

test:
  v -cc gcc test cairn/
