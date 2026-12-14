#!/bin/sh
set -eu

exec "$1" --address "$2" stats --no-stream \
	--format '{{.ID}}|{{.Name}}|{{.CPUPerc}}|{{.MemUsage}}|{{.MemPerc}}'
