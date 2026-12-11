# Session Progress: 20260821-openproject-dashboard-revamp

## What was accomplished

This session produced the next iterative plan for the OpenProject dashboard revamp, then reviewed it against the existing WSL infrastructure and refined it.

Completed synthesis steps:
- Extracted all 14 OP-REVAMP notes from Anthony's Open WebUI notes database (4 config files, 10 shell scripts, 3 runtime state files).
- Verified `/home/ls-shared-dev/agent-guides/AOM.md` is the current operating manual (v1.2, 2026-07-22) and followed its plan/progress/change-log contracts.
- Mapped every note to a concrete file-creation task under `/home/anthonyturgman/openproject/`.
- Reviewed the plan against the live OpenProject 17.6.0 deployment: custom Dockerfile, Caddy proxy, Cloudflare Access SSO, `community_unlock.rb` unlocking `:portfolio_management`, and the existing `scripts/backup-logical.sh`.
- Added refinements to the plan: internal API endpoint requirement, pre-deployment backup gate, portfolio-project membership step, premium-feature verification, and a `docs/deployment-context.md` artifact.
- Updated the plan to use 24 tasks with unique IDs and updated `files_to_create` accordingly.
- Wrote `PLAN-20260821-openproject-dashboard-revamp.json`, `PROGRESS-20260821-openproject-dashboard-revamp.md`, and `~/ai-stack-logs/change-log-20260821-openproject-dashboard-revamp.json`.

## Bugs found and fixed

- **Stale hardcoded paths:** source notes referenced `~/home/ls-shared-dev/openproject-revamp/`. The plan now requires every path to be translated to `/home/anthonyturgman/openproject` and includes a global verification task.
- **Missing backup gate:** original plan did not reference the existing `scripts/backup-logical.sh`. Added task 20 as a high-risk pre-deployment backup gate.
- **Missing internal-network context:** original plan implied the public `https://projects.livesolutionsnow.com` URL. Added explicit requirement that API scripts default to the internal WSL endpoint (`http://localhost:8080`) and warn that Cloudflare Access SSO blocks unauthenticated public API calls.
- **Missing portfolio-project prerequisite:** original `configure-portfolios.sh` did not account for OpenProject's requirement that portfolio projects be marked as such. Added task 21 to record portfolio-project membership in `state/portfolio-projects.jsonl`.
- **Missing deployment-context doc:** added task 3 to create `docs/deployment-context.md` capturing the custom Dockerfile, Caddy proxy, Cloudflare Access, and `community_unlock.rb` context.

## Architectural decisions

- **Repo root is authoritative:** all artifacts live in `/home/anthonyturgman/openproject/` (the existing git repo for the OpenProject deployment), not under `/home/ls-shared-dev/openproject-revamp`.
- **Deployment context is out of scope for code changes:** the custom `Dockerfile`, Caddy proxy, Cloudflare Access SSO, and docker-compose files are not modified by this revamp. Only dashboard configs, deployment scripts, and state files are added.
- **No live API calls in this session:** every script that touches the OpenProject API must be created with a dry-run/syntax-only guard and must not be executed now. The API deployment phase requires separate risk evaluation and user approval.
- **Secrets handled via env.sh only:** `env.sh` will load `OP_TOKEN` from the environment or an external secrets path. No token value is embedded in any script or config.
- **Internal endpoint only:** API scripts default to `http://localhost:8080` (or the Caddy container / openproject-web container as determined later). The public `https://projects.livesolutionsnow.com` URL is not usable for API automation because Cloudflare Access SSO blocks unauthenticated requests.
- **Portfolio feature is enabled:** `openproject-config/initializers/community_unlock.rb` unlocks `:portfolio_management`, so the Portfolios module work is supported, but individual projects must still be marked as portfolio projects before portfolio-level API calls succeed.
- **Pre-deployment backup is mandatory:** before any live API deployment, `scripts/backup-logical.sh` must run and produce a non-zero PostgreSQL logical backup artifact.
- **State files are placeholders:** `state/baseline-snapshot.json`, `state/query-mapping.jsonl`, `state/validation-report.json`, and `state/portfolio-projects.jsonl` are created empty and populated only by later script runs.
- **AOM compliance:** one task at a time, every task has verification and rollback_steps, and plan/progress/change-log artifacts are produced as required.

## Open questions / next session

Resolved since last update:
- **Internal API endpoint:** Use `op_curl()` from `env.sh`, which runs `docker compose exec -T web curl` with `Host: projects.livesolutionsnow.com` and `X-Forwarded-Proto: https`.
- **Portfolio-project membership:** Initial portfolio projects are `14` (Mojave Bldg 15 Kitting Automation) and `20` (LiveInk Ink Monitoring & Adjustment System), recorded in `state/portfolio-projects.jsonl`.
- **Token handling:** `OP_TOKEN` is read from the environment or `~/.secrets/openproject/op-token.txt` via `env.sh`.

Remaining:
1. **Secrets location:** Should `.secrets/op-token.txt` remain outside the repo at `~/.secrets/openproject/op-token.txt`?
2. **Widget/API validation:** Do the widget identifiers and API endpoints in the notes need to be validated against OpenProject 17.6.0 Community Edition before deployment?
3. **Config completeness:** Should the config files be extended to include `enabled_modules` and role-level visibility rules?
4. **Multi-task approval:** Confirm whether the next session may execute multiple tasks or must run one at a time.

## State snapshot (deltas from previous session)

- No files under `/home/anthonyturgman/openproject/` have been modified except the plan/progress files and the new revamp scaffolding.
- No files have been written under `/home/ls-shared-dev`.
- The OpenProject service, proxy, docker-compose files, `.env`, and custom plugin remain untouched.
- Deliverables produced by this session:
  - `/home/anthonyturgman/openproject/PLAN-20260821-openproject-dashboard-revamp.json` (24 tasks, complete)
  - `/home/anthonyturgman/openproject/PROGRESS-20260821-openproject-dashboard-revamp.md` (revised)
  - `/home/anthonyturgman/openproject/docs/deployment-context.md`
  - `/home/anthonyturgman/openproject/configs/*.json` (4 files)
  - `/home/anthonyturgman/openproject/scripts/*.sh` (9 new scripts plus `env.sh`, all using `op_curl`)
  - `/home/anthonyturgman/openproject/state/*` (4 placeholder files; `portfolio-projects.jsonl` populated)
  - `~/ai-stack-logs/change-log-20260821-openproject-dashboard-revamp-execution.json`
  - `~/ai-stack-logs/REVISION-20260821-openproject-dashboard-revamp.md`

