# OpenProject 18 upgrade readiness (analysis, not executed)

**Status:** analysed 2026-12-10, deliberately **not** scheduled. The current
upgrade plan targets 17.9.11 (`PLAN-20261210-openproject-upgrade-17.9.11.json`).

## What upstream offers

| Line | Latest | Released | Notes |
|------|--------|----------|-------|
| 17.x | **17.9.11** | 2026-12-09 | Same minor line as the running 17.8.0. Security fixes only + features. |
| 18.x | 18.0.2 (18.0-rc also published 2026-12-10) | 2026-12-09 | New major line. |

The compose file tracks `origin/stable/17`; upstream `stable/17` currently only
bumps the hocuspocus image to `17.9.11` and edits a comment in
`.env.example`.

## Why 18.0 is not a drop-in for this deployment

1. **PostgreSQL 18.** New Compose installs default to PostgreSQL 18 with
   pgvector. Upstream states explicitly that existing databases are *not*
   upgraded automatically and that `POSTGRES_VERSION=17` alone is not enough,
   because PostgreSQL 18 uses a different container data layout. This
   deployment pins `postgres:17` and owns a live PGDATA volume, so 18.0 needs
   a deliberate PG 17 -> 18 migration (pg_upgrade or dump/restore into a new
   volume) plus `control/Dockerfile` rebuilt on `postgres:18` with both
   major-version binaries.
2. **Data model changes.** 17.x -> 18.0 migrates project-specific work package
   custom field configurations into *type variants* (migrated variants are
   created automatically and need admin review), and every work package status
   must be assigned a category (To-do / In progress / Closed).
3. **UI redesign.** 18.0 ships a refreshed design and a new header. The Live
   Solutions branding is a custom stylesheet
   (`custom-plugin/openproject-livesolutions/.../theme.css`) plus a logo
   partial; both need a visual regression pass against 18.0 markup.
4. **Configuration surface changes.** Custom fields moved into their own
   administration areas, the "Copy to other types" workflow action was
   removed, and work packages/boards are auto-enabled with Backlogs.
5. **API changes.** The API version moves with the major release; anything
   written against the 17.x API (`openproject-config/initializers/
   budget_api_writes.rb`, `project_delete_api.rb`, the request-portal
   service) must be re-checked.

## What was verified to be safe

* All patch targets still exist in `v18.0.2`
  (`app/controllers/concerns/accounts/current_user.rb`,
  `lib/api/decorators/query_params_representer.rb`,
  `app/services/work_packages/shared/all_days.rb`, `app/models/relation.rb`,
  `app/models/user_preference.rb`, `app/models/enterprise_token.rb`,
  `app/models/user.rb`) - the plugin will not crash on a missing constant.
* The custom plugins are plain Rails engines with no API-version pin, so they
  load on 18.x.

## Recommended sequence when 18 is taken

1. Finish and verify the 17.9.11 upgrade first (the security fixes).
2. Snapshot: physical backup + logical dump + a full clone of the repo with
   the current image digests.
3. Stand up a **parallel** stack on PostgreSQL 18 with a restored copy of the
   data, on a second port, and validate SSO, branding, permissions, the
   request portal and the plugins there.
4. Only then migrate the production volume, with the 17.x stack kept
   available for rollback.
5. Post-upgrade admin work: assign status categories, review migrated type
   variants, re-check theme.css against the new header markup.

## Pricing / feature note

OpenProject 17.9 moved *date alerts* into the Community edition, so the
`community_unlock.rb` list still works (an already-unlocked feature stays
unlocked) but that entry becomes redundant. 18.0 moves the MCP Server into
the Community edition as well.
