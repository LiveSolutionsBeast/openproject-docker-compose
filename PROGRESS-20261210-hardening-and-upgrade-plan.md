# Session Progress: 20261210-hardening-and-upgrade-plan

## What was accomplished

1. **Parham Javadin permanently deleted.** `Users::DeleteService` (run as admin
   Anthony) marked the account deleted and enqueued `Principals::DeleteJob`;
   the job finished with no error. The `users` row is gone and his 4 project
   memberships were removed. He owned no work packages, journals or time
   entries, so nothing was orphaned. Backup taken first:
   `state/backups/openproject-pre-userdeletion-*.sql.gz`.
   **Jesse does not exist** in the instance - request ignored as instructed.
2. **Everything runtime-critical is now tracked in git.** Before this session
   the SSO initializer, the premium-unlock initializer, the other six
   initializers, the whole request-portal plugin (14 files, copied into the
   image by the Dockerfile), the smtp relay and 13 operational scripts existed
   **only on disk**. A fresh clone or `git clean` would have broken SSO, the
   premium unlock and the image build. All are committed now
   (branch `fix/upgrade-survival-hardening`, commit `1660061`).
3. **Global-role provisioning is repeatable.**
   `scripts/provision-ls-global-role.sh` (+ `.rb`) recreates the
   `LiveSolutions User` global role, restores its permissions
   (`add_project`, `view_all_principals`, `view_user_email`) and grants it to
   every non-admin `@livesolutionsnow.com` account. First run granted the role
   to `sean@` and `ai-agent-bot@` (staff accounts that predated the fix);
   second run reported `granted=0` (idempotent). The upgrade wrapper now runs
   it after every upgrade and every restore.
4. **Health checks now cover the fix and stop producing false failures.**
   New sections assert the provisioning initializer, the role, its three
   permissions and that every staff account holds the role. The two public
   checks now send a browser User-Agent - Cloudflare's managed challenge
   answers `403` to the default curl UA, which made them fail spuriously and
   would have triggered an **automatic rollback during an upgrade**.
   `scripts/health-check.sh` now reports `HEALTH CHECK PASSED`.
5. **Dockerfile hardening.** The image build now fails loudly when a required
   customization is missing from the build context, and the base image became
   the build argument `BASE_IMAGE` (wired to `${TAG}` in
   `docker-compose.override.yml`) so the upstream OpenProject version can be
   pinned instead of hardcoded. Image rebuild verified.
6. **`.gitignore`** now excludes `.env.bak-*`, `*.bak-*`, `OF`, `PYEOF`,
   `openproject-config/bundle/`, `state/` and `__pycache__/`.
7. **Update analysis and plan.** See below.

## Bugs found and fixed

- `scripts/health-check.sh` public-URL checks always failed from this host
  (403 from the Cloudflare managed challenge). Same root cause had already
  been fixed in `scripts/global-health-check.sh`; the fix was not applied to
  the health checker. Left unfixed, every upgrade would have rolled itself
  back.
- The Dockerfile build guard was initially written as a plain `RUN test -f ...`
  against the image WORKDIR (`/app`) instead of the build context, so it
  failed the build. Rewritten as a BuildKit `--mount=type=bind` check.

## Architectural decisions

- The `LiveSolutions User` global role stays the single mechanism for staff
  capabilities. Project membership is deliberately **not** bulk-assigned;
  members are added per project as needed.
- The builtin `Standard global role` was left untouched (zero permissions) -
  the explicit givable role is used instead.
- The floating `17-slim` tag is being replaced by a pinned `TAG` +
  `BASE_IMAGE` argument (task 2 of the upgrade plan) so an upgrade is
  deterministic and reversible with a one-line change.
- OpenProject 18.0 is **not** in the upgrade plan: it needs a PostgreSQL 17 to
  18 migration, a theme/plugin review against the new UI and post-upgrade
  admin work (status categories, migrated type variants).

## Open questions / next session

- The hardening commit is **local only** - `git push` to the fork failed
  because no GitHub credentials are configured (`gh` is not logged in). Run
  `gh auth login` and push `fix/upgrade-survival-hardening`.
- Execute `PLAN-20261210-openproject-upgrade-17.9.11.json` when the user gives
  the go-ahead (17.8.0 -> 17.9.11; three GHSA fixes land with it).
- Optional cleanup: the Cloudflare Access logic exists twice - in
  `openproject-config/initializers/cloudflare_access_auth.rb` and in
  `custom-plugin/openproject-livesolutions/.../current_user_cloudflare_patch.rb`.
  Both are gated by `TRUST_CF_ACCESS_EMAIL=true` and both call `super`, so
  behaviour is correct, but the duplication is a maintenance risk.

## State snapshot (deltas from previous session)

| Item | Before | After |
|------|--------|-------|
| OpenProject version | 17.8.0 | 17.8.0 (upgrade planned, not executed) |
| Users | 20 (incl. Parham) | 19 (Parham deleted) |
| `LiveSolutions User` holders | 3 | 5 (sean@, ai-agent-bot@ added by the repair pass) |
| Git branch | `fix/incident-recovery-hardening` | `fix/upgrade-survival-hardening` @ `1660061` |
| Tracked customizations | 7 initializers + plugins missing from git | all tracked |
| Health check | failing 2 public checks | `HEALTH CHECK PASSED` |
