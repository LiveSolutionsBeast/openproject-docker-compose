# Session Progress: 20261210-newuser-global-role

## What was accomplished

New staff accounts (Catherine, Caz, Julian) could not create projects and had no
useful capabilities. Root cause and fix:

**Root cause.** OpenProject 17 splits permissions into project roles and global
roles. `:add_project` is declared `permissible_on: :global`
(`config/initializers/permissions.rb:34`) and the project creation contract
checks `user.allowed_globally?(:add_project)`
(`app/contracts/projects/create_contract.rb:98`). The only global role every
account inherits is the builtin **"Standard global role"** (roles.id=15), which
on this instance holds **zero** permissions, and there were **no** global role
memberships in the database (`members` rows with `project_id IS NULL` = 0).
New accounts created by our Cloudflare Access SSO initializer
(`openproject-config/initializers/cloudflare_access_auth.rb`) are created with
no roles at all, and the three users are not members of any project, so their
only rights came from the builtin read-only "Non member" role (15 read
permissions, 2 public demo projects visible, 2 users visible).

**Fix applied.**

1. New givable global role **"LiveSolutions User"** (roles.id=16) with
   `add_project`, `view_all_principals`, `view_user_email`.
2. Assigned to users 30 Catherine, 29 Caz, 28 Julian (global memberships,
   members 87/88/89, `project_id NULL`).
3. New initializer `openproject-config/initializers/ls_user_provisioning.rb`
   (mounted read-only into `/app/config/initializers/custom/`) creates the role
   on demand and assigns it to every account whose mail ends in
   `@livesolutionsnow.com` via an `after_create` callback on `User`. This covers
   Cloudflare Access SSO auto-provisioning, admin-created users and
   self-registration.
4. `docker compose restart web` to load the initializer (no image rebuild).

**Backup taken before any change:**
`state/backups/openproject-pre-globalrole-20261210-162739.sql.gz` (pg_dump).

## Bugs found and fixed

None beyond the root cause above. The pre-existing `400 Invalid host_name
configuration` on `http://localhost:8080/login` is expected (host allowlist),
not a regression.

## Architectural decisions

- A **separate givable global role** was used rather than granting
  `add_project` to the builtin "Standard global role", so external accounts
  (ppg.com, qcomp.com) are unaffected.
- Auto-provisioning lives in an **initializer** (mounted, no image rebuild)
  rather than in the `openproject-livesolutions` plugin, because plugin edits
  require a full image rebuild.
- `add_portfolios` / `add_programs` were deliberately **not** granted — those
  restructure the org chart and stay an admin/organiser action.

## Open questions / next session

- Catherine/Caz/Julian still see only the 2 **public** demo projects. The 11
  real projects are `public = false`, so browsing them needs **project
  membership** (e.g. as Reader in the top-level LS projects: 059831-PPG id 13,
  Bay Cities id 19, Requests id 16, LBCC MM146 id 28, bridge-fix-verify id 18).
  Awaiting the owner's decision on which projects and which role.
- Existing LS staff **Parham Javadin** and **Sean Douglass** were not given the
  global role (only the three named users plus future accounts were in scope).
- Verification scripts left in `state/`: `ls_global_role_setup.rb`,
  `ls_provisioning_check.rb`, `ls_project_creation_check.rb`.

## State snapshot (deltas from previous session)

- roles: +1 (id 16 "LiveSolutions User", type GlobalRole, builtin 0)
- members: +3 global memberships (project_id NULL) for users 28, 29, 30
- files: +1 `openproject-config/initializers/ls_user_provisioning.rb`
- container: `openproject-web-1` restarted, healthy
