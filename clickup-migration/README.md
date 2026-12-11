# ClickUp → OpenProject Migration

This directory contains a Python utility that migrates ClickUp Spaces, Folders, Lists, and Tasks into OpenProject Projects and Work Packages via the public APIs.

## Required environment variables

Set in `/home/anthonyturgman/openproject/.env` (chmod 600):

| Variable | Value / How to obtain |
|----------|----------------------|
| `CLICKUP_API_TOKEN` | ClickUp personal API token |
| `CLICKUP_WORKSPACE_ID` | ClickUp workspace ID (pre-filled: `42068427` = Live Solutions Workspace) |
| `OPENPROJECT_BASE_URL` | `https://projects.livesolutionsnow.com` |
| `OPENPROJECT_API_KEY` | Admin user's OpenProject API key. **The key in `.env` is non-admin and cannot create projects.** Generate an admin API key before live migration (see below). |
| `CLICKUP_SPACE_IDS` | Optional comma-separated list of Space IDs to migrate. If omitted, all spaces are migrated. |
| `DRY_RUN` | Set to `true` to preview without creating anything. |

## Run the migration

From `/home/anthonyturgman/openproject`:

```bash
set -a
source .env
set +a

# 1. Preview (no writes)
DRY_RUN=true python3 clickup-migration/migrate.py

# 2. Live run
DRY_RUN=false python3 clickup-migration/migrate.py
```

Or run inside the OpenProject container. Because OpenProject is behind Cloudflare Access, use the **internal proxy URL** and an **admin API key**:

```bash
set -a
source .env
set +a

docker run --rm --network openproject_frontend \
  -v /home/anthonyturgman/openproject/clickup-migration:/var/openproject/clickup-migration:ro \
  -e OPENPROJECT_API_KEY="$OPENPROJECT_ADMIN_API_KEY" \
  -e OPENPROJECT_BASE_URL=http://openproject-proxy-1 \
  -e CLICKUP_API_TOKEN="$CLICKUP_API_TOKEN" \
  -e CLICKUP_WORKSPACE_ID="$CLICKUP_WORKSPACE_ID" \
  -e DRY_RUN=true \
  -e CLICKUP_SPACE_IDS=90113874018 \
  python:3.12-slim bash -c \
    'pip install requests -q > /dev/null 2>&1; python3 /var/openproject/clickup-migration/migrate.py'
```

## What gets migrated

| ClickUp | OpenProject | Notes |
|---------|-------------|-------|
| Space | Project | Top-level project |
| Folder | Sub-project | Created under the Space project |
| List | (grouping; tasks land in the Folder/Space project) | Currently no direct OpenProject equivalent; tasks are created in the corresponding project |
| Task | Work Package | Subject, markdown description, dates, estimated time, percent complete, priority, status, assignee |
| Assignee | Assignee | Matched by email address |
| Status | Status | Matched by name (case-insensitive) |
| Priority | Priority | Urgent→Immediate, High→High, Normal→Normal, Low→Low |
| Parent/Subtask | Parent work package | Set in a second pass after all WPs are created |

## What is NOT migrated automatically

- Comments
- Attachments
- Checklists (can be appended to description later)
- Tags (OpenProject has no direct tag model; consider custom fields)
- Custom fields (requires pre-creating matching custom fields in OpenProject)
- Time entries / time logs
- Views, dashboards, docs

## Pre-migration checklist

1. **Create an admin OpenProject API key.** The API key must belong to an admin account because the script creates Projects. Generate one from the admin account at **My Account → API access**, or use Rails: `Token::API.create!(user: User.find(4))`. Export it as `OPENPROJECT_API_KEY`.
2. **Map statuses.** Review ClickUp status names against OpenProject work-package statuses. The script already maps common PPG statuses; adjust `CLICKUP_STATUS_TO_OP` in `migrate.py` if needed.
3. **Invite/import users.** The script matches assignees by email. For PPG, only 2 of 12 ClickUp assignees currently exist in OpenProject; pre-create placeholder users for the rest if you want assignments preserved.
4. **Run DRY_RUN=true first** to validate the mapping without creating projects.

## Post-migration

- Verify project hierarchy in OpenProject.
- Re-run with `CLICKUP_SPACE_IDS=<id>` for incremental space migrations.
- Manually migrate comments/attachments/checklists if needed.
