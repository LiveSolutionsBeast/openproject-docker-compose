# OpenProject Dashboard Revamp — Deployment Context

**Version:** 1.0  
**Date:** 2026-08-21  
**Scope:** Documents the deployment boundary and constraints for the dashboard revamp work. No service-level changes are made by this revamp.

## Live deployment

- **Product:** OpenProject 17.6.0 Community Edition
- **Repository root:** `/home/anthonyturgman/openproject`
- **Custom build:** `Dockerfile` at repo root; image built locally and extended by `docker-compose.override.yml`
- **Proxy:** Caddy (`openproject-proxy-1`) terminates TLS and routes to the `openproject-web-1` container on port `8080`
- **Public hostname:** `https://projects.livesolutionsnow.com`
- **Authentication:** Cloudflare Access with Azure AD SSO — public API calls without an authenticated browser session are blocked
- **Internal access:** API automation must run from the WSL host or inside the Docker network using an internal endpoint and an OpenProject API token

## Network endpoints

| Endpoint | Use | Notes |
|---|---|---|
| `https://projects.livesolutionsnow.com` | Human browser access only | Cloudflare Access SSO; do not use in scripts |
| `http://localhost:8080` | Preferred API endpoint from WSL host | Routed through Caddy proxy container to web backend |
| `http://openproject-web-1:8080` | Internal Docker network endpoint | Use only when running inside a container on `ai-net` / project network |

## Premium features

The custom initializer at `/home/anthonyturgman/openproject/openproject-config/initializers/community_unlock.rb` unlocks premium feature symbols including `:portfolio_management`. This means the Portfolios module APIs are available, but individual projects must still be explicitly marked as portfolio projects before portfolio-level API calls succeed.

## Backup

Before any script executes live API calls against the running OpenProject service, invoke:

```bash
/home/anthonyturgman/openproject/scripts/backup-logical.sh
```

Confirm a non-zero PostgreSQL logical backup artifact is produced. The deployment phase must abort if the backup fails or is missing.

## Out of scope for this revamp

- `Dockerfile`
- `docker-compose.yml` and `docker-compose.override.yml`
- `.env`
- `proxy/Caddyfile`
- Custom plugin code under `custom-plugin/`
- `openproject-config/initializers/*` (read-only verification only)

## In scope for this revamp

- `configs/` — dashboard and query JSON definitions
- `scripts/` — deployment, validation, snapshot, and rollback scripts
- `state/` — runtime-generated mapping and report files
- `docs/deployment-context.md` — this file
