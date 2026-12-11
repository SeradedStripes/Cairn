# Shell

Shell scripts used by Cairn live in `scripts/`.

Each script is embedded into the binary at build time.
Add a script to the `Script` enum and the `source` function in `shell.v` to make it available.

Keep each script focused on a single task so it stays easy to embed and invoke from the V code.
