# OpenProject Upgrade Hardening Guide

This document describes the hardening layer added to this OpenProject Docker
Compose deployment so that upstream updates can be applied without data loss,
formatting/style regressions, or prolonged outages.

It is stored in `docs/` (not in the upstream `README.md`) so it survives
`git pull origin stable/17`.

## 1. What is protected

| Asset | Location / mechanism | Protection |
|-------|----------------------|------------|
| PostgreSQL data | Named volume `openproject_openproject_pgdata` | Offline physical tarball + live logical `pg_dumpall` |
| OpenProject attachments/assets | Bind mount `/var/openproject/assets` | Offline tarball in `backups/` |
| Brand CSS / custom theme | `custom-plugin/openproject-livesolutions/.../theme.css` mounted to `/app/public/stylesheets/livesolutions-theme.css` | Health check verifies it is served after every restart |
| Custom plugin | `custom-plugin/openproject-livesolutions/` copied into image by `Dockerfile` | Verified present by health check; version compatibility still needs manual review on major upgrades |
| Cloudflare Access SSO | `openproject-config/initializers/cloudflare_access_auth.rb` mounted to `/app/config/initializers/custom/` | Verified present by health check |
| Hierarchy collapse state (#777) | `db/migrate/20260825210000_create_user_hierarchy_collapse_states.rb` + backend API | Migration must be run after image rebuild; state persists per user across browsers |
| Pagination default 100 (#778) | `lib/open_project/livesolutions/patches/query_params_representer_patch.rb` | Enforced at API level for all users and queries |
| Premium feature unlock | `openproject-config/initializers/community_unlock.rb` mounted to `/app/config/initializers/custom/` | 23 enterprise features unlocked; verified present by feature check |
| Staff global role | Global role `LiveSolutions User` (DB) + `openproject-config/initializers/ls_user_provisioning.rb` | Role + permissions + assignments re-applied after every upgrade/restore by `scripts/provision-ls-global-role.sh`; asserted by health check |
| Request portal plugin | `custom-plugin/openproject-request-portal/` copied into the image by `Dockerfile` | Tracked in git; build fails if the gemspec is missing |
| Proxy / Caddyfile | `proxy/Caddyfile` bind-mounted | Preserved during `git pull` by upgrade wrapper |
| Secrets | `.env` (gitignored) | Never committed; restored automatically after `git pull` |
| All of the above | Git-tracked files | Every runtime-critical customisation is committed. `git clean -fdx` or a fresh clone now reproduces the working stack; `Dockerfile` fails the build when a required file is missing |

## 2. Files added by hardening

```text
scripts/
  upgrade.sh           # Orchestrated upgrade with backup, dry-run, rollback
  health-check.sh      # Post-upgrade / periodic validation
  backup-logical.sh    # Live logical SQL backup while stack is up
control/
  Dockerfile           # Now based on postgres:17-bookworm with PG upgrade tools
  backup/entrypoint.sh # Physical offline backup (PGDATA + OPDATA + manifest)
  restore/entrypoint.sh # Restore a backup set and relaunch
  upgrade/scripts/00-db-upgrade.sh # Version-agnostic pg_upgrade wrapper
docs/
  UPGRADE_HARDENING.md # This document
```

## 3. Normal upgrade workflow

Run everything from `/home/anthonyturgman/openproject`.

### 3.1 Preview what upstream will change (safe)

```bash
./scripts/upgrade.sh --dry-run
```

This fetches `origin/stable/17`, shows the diff, verifies custom files are
present, and prints the commands it would run. No containers are modified.

### 3.2 Perform the upgrade

```bash
./scripts/upgrade.sh
```

The wrapper executes, in order:

1. Verifies the merged Docker Compose configuration is valid.
2. Verifies all custom files exist (including the request-portal plugin, the
   SSO initializer, the premium-unlock initializer and the user-provisioning
   initializer/script).
3. Runs the pre-upgrade feature/compatibility check.
4. Records the **running** OpenProject version and re-tags that exact image
   under `openproject-livesolutions/openproject:<version>-slim`, so a rollback
   can restart it without a registry pull or a rebuild.
5. Pauses the watchdog — writes `state/.upgrade-in-progress` **and stops the
   watchdog container** — so it cannot restart the stack mid-upgrade.
6. Stops the stack, so the backup and any `pg_upgrade` get exclusive access
   to PGDATA.
7. Takes an **offline physical backup** of PGDATA and OPDATA with a timestamped
   manifest in `backups/`, then verifies the archive really contains a
   restorable cluster (`PG_VERSION` present, size > 1 MiB). If the backup
   fails, the stack is brought back up and the upgrade aborts — nothing has
   been mutated yet.
8. Pulls upstream changes (`git merge origin/stable/17`).
   - If a merge conflict occurs, it aborts the merge and restores your local
     `docker-compose.override.yml` and `.env`.
9. Runs the database major-version upgrade container only if the PG version
   changed.
10. Restarts the stack with `docker compose up -d --build --pull always`.
11. Re-applies the `LiveSolutions User` global role to every staff account
    (`./scripts/provision-ls-global-role.sh`) — idempotent, safe to repeat.
12. Runs `./scripts/health-check.sh`. If it fails, **automatically restores the
    backup and restarts the previous version**.
13. Runs the premium-feature check a second time.
14. Commits the upstream merge — only once the upgraded stack has proven
    healthy. A failed commit is reported but does **not** roll back a
    working stack.

Any failure between steps 8 and 13 triggers the automatic rollback. The
watchdog is resumed on every exit path, including an interrupted run.

### 3.3 Repairing global roles on demand

If staff accounts lost their global role (for example after restoring an old
backup), re-apply it without a full upgrade:

```bash
./scripts/provision-ls-global-role.sh
```

The script creates the `LiveSolutions User` global role when it is missing,
restores its three permissions (`add_project`, `view_all_principals`,
`view_user_email`) and grants it to every non-admin account on
`@livesolutionsnow.com`. It is idempotent: a second run reports
`granted=0`.

## 4. Manual rollback

If anything is wrong after an upgrade, restore the latest backup and restart:

```bash
./scripts/upgrade.sh --restore-only
```

Or restore a specific timestamp:

```bash
RESTORE_TIMESTAMP=1782965033 docker compose -f docker-compose.yml -f docker-compose.control.yml run --rm restore
docker compose up -d
```

## 5. Additional live backups

The offline physical backup used by `upgrade.sh` is tied to the PG version
running in the volume. For extra safety (especially before a major Postgres
upgrade), create a portable logical dump while the stack is running:

```bash
./scripts/backup-logical.sh
```

The resulting `*.sql.gz` can be restored into a fresh Postgres container of any
major version.

## 6. Periodic health checks

Run the health checker manually or from a cron job:

```bash
./scripts/health-check.sh
```

It verifies:

- Required containers are running.
- PostgreSQL is ready and the `users` table is readable.
- The OpenProject `/health_checks/default` endpoint returns success.
- The Live Solutions brand CSS is reachable.
- The custom plugin directory is mounted.
- The Cloudflare Access initializer is present.
- The Live Solutions user-provisioning initializer is present.
- The `LiveSolutions User` global role exists and carries all three
  permissions (`add_project`, `view_all_principals`, `view_user_email`).
- Every non-admin `@livesolutionsnow.com` account holds that global role.
- The hierarchy-collapse backend migration has been applied
  (`user_hierarchy_collapse_states` table exists).
- The pagination-default patch is active (an API query returns `pageSize=100`
  when no explicit page size is requested).
- The public login page is reachable via Cloudflare Tunnel.
- The asset directory is accessible.

## 7. Premium features

The deployment unlocks 23 OpenProject Enterprise features via
`openproject-config/initializers/community_unlock.rb` (see
`docs/PREMIUM_FEATURE_UNLOCK_PLAN.md`). This file is mounted into the
container just like the Cloudflare Access initializer.

Before any upgrade, the feature check verifies:

- `community_unlock.rb` exists and is mounted.
- All 23 expected feature symbols are present in the unlock list, and the count in the
  initializer matches the expected list.
- Upsell banner suppression (`ee_hide_banners = true`) is configured.

After the upgrade, the same checks run again; if any fail, the orchestrator
rolls back to the pre-upgrade backup so the premium features stay unlocked.

## 8. How the automatic rollback works

Three pieces have to line up for a rollback to be safe, and each one has
failed in a way that was silent before.

**The rollback target is the running version, not the pinned one.** `TAG` in
`.env` is deliberately pinned to the *new* version before an upgrade runs, so
reading it during a rollback would restore the old database but boot the new
code against it. The wrapper instead reads `/app/PRODUCT_VERSION` from the
running container and re-tags that exact image under
`openproject-livesolutions/openproject:<version>-slim`, then restarts with
`--no-build` — no registry pull, no rebuild, no network dependency.

**The backup must be a real cluster.** `docker-compose.control.yml` mounts the
named volume `openproject_openproject_pgdata` (the same volume the stack
uses). An earlier version bound a host path that did not exist, so every
"physical backup" was a 105-byte empty tarball and a rollback would have
restored an empty database. The wrapper now verifies the archive contains a
`PG_VERSION` file and is larger than 1 MiB before it will proceed.

**The watchdog must not race the upgrade.** The watchdog recovers a downed
stack with `docker compose up -d`, which would restart the *previous* image in
the middle of the upgrade window. Two mechanisms guard against this:

- The upgrade writes `state/.upgrade-in-progress` and **stops the watchdog
  container** for the duration, restarting it afterwards. Stopping the
  container matters because a running shell has already parsed its script
  into memory — editing `watchdog-loop.sh` on disk does not change what an
  already-running watchdog executes.
- The watchdog reads the marker itself and skips recovery while it exists.
  The marker carries a timestamp; if it is more than an hour old (an upgrade
  that was killed) the watchdog treats it as stale and resumes recovery, so a
  crashed upgrade can never leave the stack permanently unrecovered.

`scripts/watchdog-loop.sh` is reached through the directory bind mount rather
than a file bind mount. A file bind mount pins one inode, so a `git checkout`
that replaces the file would leave the container running the old code
forever.

## 9. Important caveats

- **`.env` is gitignored** and must never be committed; the upgrade wrapper
  restores it after `git pull`, but you should keep an encrypted off-host copy
  as well. `docker-compose.override.yml` is listed in `.gitignore` **and
  tracked** in this fork — tracked files ignore `.gitignore`, so the override
  (branding mounts, initializers mount, health checks) does survive a pull.
  Do not `git rm --cached` it.
- **`backups/` may be owned by root** if created by the control-plane container.
  Ensure the host user can write to it, or `chown -R 1000:1000 backups/` after
  the first backup.
- **Major OpenProject version upgrades** (e.g., 17 → 18) may break custom
  plugin hooks or CSS selectors. The health checks will catch a missing CSS
  file or initializer, but you must still review upstream release notes and
  update `theme.css` / plugin code as needed.
- **Major PostgreSQL upgrades** from a version older than 17 require PG binaries
  for both the old and new versions in the control image. If you are on PG 13 and
  need to migrate to 17, extend `control/Dockerfile` to install the old
  `postgresql-13` package from apt.postgresql.org, or restore a logical backup
  into a fresh PG 17 volume.

## 10. Disaster-recovery checklist

1. Stop the stack: `docker compose down`
2. Identify the backup timestamp to restore: `ls -1 backups/*-manifest.txt`
3. Restore: `RESTORE_TIMESTAMP=<ts> docker compose -f docker-compose.yml -f docker-compose.control.yml run --rm restore`
4. Start: `docker compose up -d`
5. Validate: `./scripts/health-check.sh`

## 11. References

- Upstream compose repo: https://github.com/opf/openproject-docker-compose
- OpenProject Docker upgrade docs: https://www.openproject.org/docs/installation-and-operations/installation/docker/
- PostgreSQL pg_upgrade docs: https://www.postgresql.org/docs/current/pgupgrade.html
