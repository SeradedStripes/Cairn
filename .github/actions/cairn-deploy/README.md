# cairn-deploy

Queues a deploy for one Cairn service through the API.

## Usage

```yaml
- uses: actions/checkout@v4
- uses: ./.github/actions/cairn-deploy
  with:
    url: http://cairn.example.test:8080
    token: ${{ secrets.CAIRN_API_TOKEN }}
    app: my-app
    service: web
    repull: true   # pull the latest image before redeploying
```

- `service_uid` can replace `app` + `service`.
- Outputs: `deployment_uid`, `action` (`deploy` or `update`).
- The token needs the `resource-deploy` permission (create it on Cairn's API page).

## Using from other repos

Reference the action by repository and path:

```yaml
- uses: SeradedStripes/Cairn/.github/actions/cairn-deploy@main
  with:
    url: http://cairn.example.test:8080
    token: ${{ secrets.CAIRN_API_TOKEN }}
    app: my-app
    service: web
```

Pin a tag or commit SHA instead of `main` if you want stable behavior.
The Cairn repository must be readable by the workflow (public, or accessible with the repo's credentials).
