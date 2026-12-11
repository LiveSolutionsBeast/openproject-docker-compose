# OpenProject Issue Tracker — Live Solutions WSL2 Deployment

This note records root causes and fixes for production issues so they are
committed to memory and searchable for future tracking.

## 2026-08-25 — Backend persistence for hierarchy collapse/expand all (#777) and pagination default 100 (#778)

### Background
Two long-standing feature requests needed to become **always-on, programmatic,
and permanent** for every existing and future user across all browsers and
devices:

- **#777** — Add work-package hierarchy "Collapse all" / "Expand all" buttons
  to the toolbar and remember the user's collapse/expand state.
- **#778** — Change the default work-package pagination from 20 to 100 items
  per page.

Earlier attempts stored state in browser `localStorage`, which is per-browser
and per-device and requires each user to "opt in" by visiting the page. That
does not satisfy the requirement of applying automatically to all users
permanently.

### Implementation
All changes live in the Live Solutions custom plugin
(`custom-plugin/openproject-livesolutions/`) and take effect the next time the
Docker image is rebuilt and the container restarts.

#### #778 — Default page size 100
- Added a monkey-patch in
  `lib/open_project/livesolutions/patches/query_params_representer_patch.rb`
  that overrides `API::Decorators::QueryParamsRepresenter#default_hash` to return
  `pageSize: 100` instead of `Setting.per_page_options_array.first` (which is
  20). This makes the API default 100 for fresh requests, embedded queries,
  exports, and any caller that relies on `QueryParamsRepresenter`.
- The existing hot-mounted JS guard
  `app/assets/javascripts/livesolutions/pagination-default.js` is kept as a
  fallback for any stale `localStorage` values in existing browsers.

#### #777 — Hierarchy collapse/expand all
- Added a backend model and table:
  - `app/models/user_hierarchy_collapse_state.rb`
  - `db/migrate/20260825210000_create_user_hierarchy_collapse_states.rb`
- The table stores, per user:
  - `all_collapsed` (boolean, default `true`) — the result of the last bulk
    collapse/expand action.
  - `collapsed_ids` (JSONB array) — individually collapsed work package ids
    when the user has mixed expand/collapse state.
- The migration seeds every existing `User` row with `all_collapsed=true`.
- A `User` model patch (`lib/open_project/livesolutions/patches/user_patch.rb`)
  creates the default row for any user created after the migration.
- A `UserPreference` patch
  (`lib/open_project/livesolutions/patches/user_preference_patch.rb`) also sets
  `per_page: 100` and `hierarchy_collapsed_all: true` defaults for any missing
  preference values.
- Added API endpoints under `/api/v3/livesolutions_hierarchy_state`:
  - `GET` — returns the current user's `{ all_collapsed, collapsed_ids }`.
  - `POST` — updates the current user's state.
  - Mounted via `lib/open_project/livesolutions/engine.rb` by reopening
    `API::V3::Root` after initialization.
- Updated the runtime JS patch
  (`app/assets/javascripts/livesolutions/hierarchy-collapse-all.js`):
  - Fetches the user's backend state on every WP table view.
  - Restores `all_collapsed=true` by collapsing every parent row; otherwise
    expands all.
  - Posts the new state to the backend whenever the user clicks
    **Collapse all** or **Expand all**.
  - Also syncs individual hierarchy-toggle changes to the backend on a
    debounced timer, so mixed states are persisted.

#### Phantom indents
The phantom-indent symptom (work-package subject columns drifting right because
stale ancestor entries accumulate during incremental row refresh) is still
mitigated by the CSS guardrail in
`app/assets/stylesheets/livesolutions/theme.css`. The underlying upstream bug is
in `frontend/src/app/features/work-packages/components/wp-fast-table/builders/single-hierarchy-row-builder.ts`;
fixing it requires rebuilding the Angular frontend image, which is out of scope
for this runtime-patch pass. The CSS guardrail remains in place.

### Files changed / added
- `custom-plugin/openproject-livesolutions/lib/open_project/livesolutions/engine.rb`
- `custom-plugin/openproject-livesolutions/lib/open_project/livesolutions/patches.rb`
- `custom-plugin/openproject-livesolutions/lib/open_project/livesolutions/patches/query_params_representer_patch.rb` (new)
- `custom-plugin/openproject-livesolutions/lib/open_project/livesolutions/patches/user_preference_patch.rb` (new)
- `custom-plugin/openproject-livesolutions/lib/open_project/livesolutions/patches/user_patch.rb` (new)
- `custom-plugin/openproject-livesolutions/app/models/user_hierarchy_collapse_state.rb` (new)
- `custom-plugin/openproject-livesolutions/db/migrate/20260825210000_create_user_hierarchy_collapse_states.rb` (new)
- `custom-plugin/openproject-livesolutions/lib/api/v3/livesolutions/hierarchy_states_api.rb` (new)
- `custom-plugin/openproject-livesolutions/app/assets/javascripts/livesolutions/hierarchy-collapse-all.js`
- `custom-plugin/openproject-livesolutions/app/views/common/_favicons.html.erb`
- `docs/ISSUE_TRACKER.md` (this section)
- `docs/UPGRADE_HARDENING.md` (updated to mention migration and API checks)

### Deployment steps required
1. Rebuild the image so the new plugin files are copied in:
   ```bash
   docker compose up -d --build --pull always
   ```
2. Run database migrations so the new table is created and existing users are
   seeded:
   ```bash
   docker exec openproject-web-1 /app/bin/rails db:migrate
   ```
   (OpenProject's `seeder` service normally runs migrations automatically on
   startup, but running it manually guarantees the new table exists.)
3. Verify the API endpoint responds for an authenticated user:
   ```bash
   docker compose exec -T web curl -fsS \
     -H 'Host: projects.livesolutionsnow.com' \
     -H 'X-Forwarded-Proto: https' \
     -H 'Accept: application/json' \
     http://localhost:8080/api/v3/livesolutions_hierarchy_state
   ```
4. Run `./scripts/health-check.sh` to confirm the stack is healthy.

### Verification
- Work-package list views load with **Collapse all** and **Expand all**
  toolbar buttons.
- After clicking **Collapse all**, refreshing the page keeps the rows collapsed.
- The same collapsed state appears when the user logs in from another browser.
- New users see the buttons and the hierarchy collapsed by default.
- The default pagination for fresh views is 100 items per page.

### Related upstream files
- `lib/api/decorators/query_params_representer.rb` (default page size)
- `app/models/user.rb` and `app/models/user_preference.rb` (preference defaults)
- `frontend/src/app/features/work-packages/components/wp-fast-table/builders/single-hierarchy-row-builder.ts` (phantom indent root cause)

### Status
Implemented 2026-08-25. Pending image rebuild and migration run.

## 2026-08-25 — 500 error when duplicating a work package to another project

### Symptom
User selects a work package, chooses **Duplicate**, picks a different target
project, and submits. The UI shows:

```text
[Error 500] An error occurred on the page you were trying to access.
If you continue to experience problems please contact your
LiveProjects - Live Solutions Management System administrator for assistance.
```

### Observed stack trace (web container log)
```text
E, [2026-08-25T19:09:47.737365 #60] ERROR -- :
[ActiveJob] [WorkPackages::BulkCopyJob]
Error performing WorkPackages::BulkCopyJob ...
ActionView::Template::Error (No route matches {action: "show", controller: "work_packages", id: nil},
possible unmatched constraints: [:id]):
app/views/work_packages/bulk/_errors.html.erb:42
app/controllers/work_packages/bulk_error_message.rb:38:in 'WorkPackages::BulkJob#bulk_error_message'
```

### Root cause
The bulk copy flow (`WorkPackages::MovesController#create`) calls
`WorkPackages::BulkCopyJob`, which runs `WorkPackages::Bulk::CopyService`.
When a copy fails validation (e.g., the work package type is not enabled in
the target project, a required custom field is missing, or the assignee is not
a member of the target project), the copied `WorkPackage` is **never persisted**
and therefore has `id: nil`.

The upstream partial `app/views/work_packages/bulk/_errors.html.erb` then calls
`work_package_path(wp)` on that unpersisted record. The Rails route for
`work_packages#show` requires a non-nil `:id` constraint, so Rails raises
`ActionView::Template::Error`, and the user gets a generic 500 page instead of
the actual validation message.

Upstream code (OpenProject 17.6.0):
```erb
<%= link_to wp&.formatted_id || "##{wp_id}", work_package_path(wp) %>
```
When `wp` is the failed copy result, `wp.id` is nil and `work_package_path(wp)`
fails.

### Fix applied
Added a view override in the Live Solutions plugin:

- File:
  `custom-plugin/openproject-livesolutions/app/views/work_packages/bulk/_errors.html.erb`
- Behaviour: only render `link_to ... work_package_path(wp)` when the work
  package is persisted (`wp&.persisted?`). For unpersisted failed copies, show
  the source/formatted ID as plain text so the user can still see which record
  failed and read the validation error message.

Mounted the override into the `web`, `worker`, and `cron` containers via
`docker-compose.override.yml`:

```yaml
- "./custom-plugin/openproject-livesolutions/app/views/work_packages/bulk/_errors.html.erb:/app/app/views/work_packages/bulk/_errors.html.erb:ro"
```

### Verification
Reproduced the failing render in a Rails runner using an unpersisted fake copy
with `ServiceResult.failure`. Before the patch the same partial raised the
route error; after the patch it rendered successfully and displayed the source
ID and error message. Containers were restarted and health checks passed.

### Related upstream files
- `/app/app/services/work_packages/bulk/copy_service.rb`
- `/app/app/services/work_packages/copy_service.rb`
- `/app/app/views/work_packages/bulk/_errors.html.erb`
- `/app/app/workers/work_packages/bulk_copy_job.rb`
- `/app/app/controllers/work_packages/moves_controller.rb`
- `/app/app/controllers/work_packages/bulk_error_message.rb`

### Status
Fixed and deployed 2026-08-25.
