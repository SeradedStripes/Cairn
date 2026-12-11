# Migrations

Each migration is a numbered SQL file.
Statements are separated by semicolons.

Add the file to the `migrations()` list in `migrations.v` so it is embedded into the binary.
The `version` in the list must match the numeric prefix of the file and must increase.
