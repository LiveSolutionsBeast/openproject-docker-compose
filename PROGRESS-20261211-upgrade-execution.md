# Session Progress: 20261211-upgrade-execution-and-safety-net-fix

## What was accomplished

OpenProject was upgraded **17.8.0 → 17.9.11** on the live stack, and the
upgrade safety net itself was fixed after it failed in three distinct ways.

**The upgrade itself.** `./scripts/upgrade.sh` ran end to end: the physical
backup was verified as a real 22 MB PG17 cluster, the custom image built
cleanly (the Dockerfile's Phase 1b customization guard passed), all 260
migrations applied with zero pending, the `LiveSolutions User` global role was
re-applied to all 5 staff accounts, and the health check passed. Data is
intact — 19 users, 13 projects, 265 work packages. The upstream `stable/17`
merge was committed as `837f1c1` (a 2-line diff: the hocuspocus tag and an
`.env.example` comment).

**The three defects.** The first upgrade run *reported a failed health check
and then carried on without rolling back*. That turned out to be three
separate bugs, none of which was a real regression:

1. **`fail()` killed the script instead of returning.** `fail()` called
   `exit 1`, so the `|| fail "..."` pattern inside a phase function terminated
   the whole script. The `if ! phase; then rollback; exit 1; fi` wrappers in
   `main()` therefore never fired — **the automatic rollback had never
   worked**. `fail()` now returns 1 and every phase function propagates it.
   The pre-mutation checks still abort via `set -e`, which is correct because
   nothing has been mutated at that point.

2. **The watchdog raced the upgrade.** The watchdog recovers a downed stack
   with `docker compose up -d`, which restarted the *previous* image in the
   middle of the upgrade window. The pause marker existed but was useless: a
   running shell has already parsed its script into memory, so editing
   `watchdog-loop.sh` on disk never changes what an already-running watchdog
   executes. The file bind mount made this permanent — it pins one inode, so
   a `git checkout` that replaces the file left the container running the old
   code forever. The upgrade now **stops the watchdog container** for the
   duration and restarts it afterwards, the script is reached through the
   directory bind mount so it is always re-read, and a stale marker expires
   after an hour so a SIGKILLed upgrade cannot leave the stack permanently
   unrecovered.

3. **Transient `exec` failures were reported as broken customizations.** A
   container being recreated mid-check makes `docker compose exec` fail. The
   health check turned that into `FAIL: ls_user_provisioning.rb initializer
   missing` — which, once bug 1 was understood, would have triggered a
   rollback of a perfectly good upgrade. The exec checks now retry, and the
   check waits for the web container to settle first.

A fourth, smaller issue: a failed pre-upgrade backup used to leave the whole
stack down. It now brings the stack back up and aborts — nothing has been
mutated at that point.

## Bugs found and fixed

| # | Where | Bug | Fix |
|---|-------|-----|-----|
| 1 | `scripts/upgrade.sh` | `fail()` called `exit 1`, so no phase failure could ever reach `rollback()` | `fail()` returns 1; each phase propagates it |
| 2 | `scripts/upgrade.sh` | Watchdog raced the upgrade window | Stop the watchdog container during the upgrade; restart it after |
| 3 | `scripts/watchdog-loop.sh` | A stale pause marker paused the watchdog forever | Marker carries an epoch; older than 1 h it is ignored |
| 4 | `docker-compose.watchdog.yml` | File bind mount pinned a stale inode | Run the script via the directory bind mount |
| 5 | `scripts/health-check.sh` | Transient `exec` failures counted as broken customizations | `web_exec()` retries; `wait_for_web()` settles first |
| 6 | `scripts/upgrade.sh` | Failed backup left the stack down | Bring the stack back up, then abort |
| 7 | `scripts/upgrade.sh` | `rollback()` aborted at its first error | Complete every step, then report its own status |

## Architectural decisions

**The rollback target is the running version, not the pinned one.** `TAG` in
`.env` is pinned to the *new* version before an upgrade runs — that is the
point of pinning it. So reading `.env` during a rollback would restore the old
database and boot the new code against it. The wrapper reads
`/app/PRODUCT_VERSION` from the running container instead, maps it to
`<version>-slim`, and re-tags that exact image under
`openproject-livesolutions/openproject:<version>-slim`. Rollback then restarts
with `--no-build`: no registry pull, no rebuild, no network dependency.

**The backup must be a real cluster, and this is checked.** An earlier
version of `docker-compose.control.yml` bound a host path that did not
exist, so every "physical backup" was a 105-byte empty tarball and a
rollback would have restored an *empty database*. It now mounts the named
volume the stack actually uses, and the wrapper refuses to proceed unless the
archive contains a `PG_VERSION` file and exceeds 1 MiB.

**The custom build gets its own image namespace.** Services use
`openproject-livesolutions/openproject:${TAG}` rather than inheriting
upstream's `openproject/openproject:${TAG}` anchor. Before this, the custom
build overwrote the local `openproject/openproject:17-slim` tag; a float back
to `17-slim` would then have made `BASE_IMAGE` resolve to our own image and
BuildKit would have stacked a build on top of itself.

**The watchdog is paused two ways on purpose.** The marker file survives the
watchdog being restarted by anything else (daemon restart, a human). The
container stop works even when the running watchdog has stale code in
memory. Neither alone is sufficient.

## Open questions / next session

- **OpenProject 18.0.2 is available** and was analysed but not attempted.
  It is not a drop-in: PostgreSQL 18 becomes the Compose default, there is a
  type-variants migration, status-category setup, a refreshed UI/header,
  custom-field admin moves, "Copy to other types" removed, and an API version
  bump. See `docs/OPENPROJECT-18-UPGRADE-READINESS.md`. This fork pins
  `postgres:17`, so the PG change is contained. The remaining work is the UI
  and API churn against our custom plugin and `theme.css`.
- **The 17.x line should be kept current.** 17.8.0 was exposed to
  GHSA-4p83-c4wg-59q4, GHSA-c5j2-2mfg-49h7 and GHSA-r374-cr8p-hmp9; 17.9.11
  also carries GHSA-2292-2q7f-ghgj. Upstream `stable/17` is now merged, so
  the next `git merge origin/stable/17` is the normal path.
- **The GitHub token was printed in plaintext earlier in the session.** It
  lives in `/home/anthonyturgman/.config/opencode-v2/gh/hosts.yml` and is
  still valid. **Rotate it.** No token reached the git config or any commit
  (verified: `grep -cE 'ghp_|gho_|github_pat_' .git/config` → 0).
- **The `LiveSolutions User` global role only grants `add_project`,
  `view_all_principals` and `view_user_email`.** New staff accounts cannot
  see private projects until a member is added per project — that is the
  agreed design (memberships are added as needed), not a defect.
- **`Project` creation requires a `workspace_type` (17.x).** The column has
  no DB default (`migration 20250731144436` sets it to `nil` after
  backfilling `project`), and `Project` validates the enum
  (`validate: true`). The UI is fine: the route default
  (`config/routes.rb:427-431`) supplies `workspace_type=project` for
  `/projects/*`, the controller builds `@new_project` from it
  (`projects_controller.rb:208`) and `Projects::Settings::TypeForm`
  (`app/forms/projects/settings/type_form.rb:34`) renders the matching
  hidden `project[workspace_type]` field. But a **direct**
  `Projects::CreateService.new(user:).call(name:, identifier:)` without
  `workspace_type` fails with
  `Workspace type is not set to one of the allowed values.` — any script or
  API integration that creates projects must pass `workspace_type: 'project'`.
  Verified 2026-12-11 on 17.9.11.

## State snapshot (deltas from previous session)

- OpenProject **17.8.0 → 17.9.11**, running on
  `openproject-livesolutions/openproject:17.9.11-slim`.
- Migrations: 260 applied, 0 pending, max version `20261123135959`.
- Data: 19 users, 13 projects, 265 work packages, 5 global-role holders
  (`ai-agent-bot@`, `catherine@`, `caz@`, `julian@`, `sean@`, all
  `@livesolutionsnow.com`).
- `TAG` in `.env`: `17-slim` → `17.9.11-slim`.
- Upstream `stable/17` merged and committed (`837f1c1`).
- Branch `fix/upgrade-survival-hardening`, head `c940eec`, **pushed to the
  fork** (`LiveSolutionsBeast/openproject-docker-compose`).
- Commits this session: `837f1c1` (merge upstream), `cb8535a` (safety-net
  fixes), `84269bc` (docs/artifacts), `c940eec` (self-verifying feature
  count).
- Watchdog recreated from `docker-compose.watchdog.yml`; it now runs the
  current script and reports "all 8 required services running".
- `./scripts/health-check.sh` → **HEALTH CHECK PASSED** (exit 0).
- `./scripts/feature-check.sh` → exit 0 ("Premium feature count matches: 23
  features").
- Final end-to-end re-verification (2026-12-11, after the stack settled):
  all 5 staff accounts hold `LiveSolutions User` with `add_project`,
  `view_all_principals` and `view_user_email`; the **UI** project-creation
  path succeeds (rolled back, project count unchanged); a new
  `@livesolutionsnow.com` account created through the **SSO code path**
  (`save(validate: false)`) is auto-provisioned with the role, while an
  `@example.com` account is not.
- A GitHub token was exposed in tool output earlier in the session — rotate
  it.
