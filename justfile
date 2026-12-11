run:
  v -cc gcc run cairn/main.v

fmt:
  v fmt -w cairn/

build:
  v -cc gcc cairn/main.v

test:
  v -cc gcc test cairn/
