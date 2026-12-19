# Traefik image

Publishes `ghcr.io/seradedstripes/cairn-traefik` on Cairn release tags.

## Bump

- The version lives only on line 1 of `Dockerfile`: `ARG TRAEFIK_VERSION=X.Y.Z`.
- Write `X.Y.Z` only - no `v` prefix, no digest, no floating tag.
- Check the upstream tag exists: `docker manifest inspect traefik:vX.Y.Z`.
- On major/minor bumps, re-check `traefik.yml` options against the release notes.
- Build locally before committing:

```sh
docker buildx build --load -t cairn-traefik:test docker/traefik
docker run --rm -p 18080:80 -p 18443:443 cairn-traefik:test
```

## Publish

- Commit the bump first, wait for CI (including integration) to pass, then tag `v*` and push the tag.
- CI only republishes when `docker/traefik/` changed since the previous tag.
- Any file change here counts, including this README.
- After publishing, confirm `latest` moved:

```sh
docker buildx imagetools inspect ghcr.io/seradedstripes/cairn-traefik:latest
```

## Avoid

- Tagging before committing the bump - it ships only with the next tag.
- Expecting a publish from a push to `main` - tags only.
- Hand-pushing images to GHCR - CI only.
- Pinning hosts to a version tag - always track `latest`.

## Roll back

- Revert the bump under `docker/traefik/`, then tag a new release.
