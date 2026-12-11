# OpenProject MCP Bridge — Capability Test Results

**Date:** 2026-07-08  
**Bridge:** `/home/anthonyturgman/ai-stack/openproject-mcp/server.py` (via mcpo, port 8001)  
**OpenProject:** 17 Community, host `projects.livesolutionsnow.com`  
**Test project:** "Bridge Test" (id 17, identifier `bridge-test`)

---

## Summary

The OpenWebUI → mcpo → server.py → OpenProject `/api/v3` chain is **functional for core CRUD operations** but has **three concrete gaps** that limit real-world task-management via AI chat.

| Verdict | Count |
|---------|-------|
| ✅ Works | 8 of 12 tools |
| ⚠️ Partial / limited | 2 |
| ❌ Not supported by bridge | 2 capabilities |

---

## Test project & work packages created

| WP ID | Type | Status | Parent | Subject |
|-------|------|--------|--------|---------|
| 757 | Milestone | Scheduled | — | Bridge MVP Milestone |
| 758 | Summary task | Not Started | — | Bridge hardening epic (summary task) |
| 759 | Task | Not Started | — | Design bridge authentication layer (REVISED) |
| 760 | Task | Not Started | — *(orphan)* | Subtask: enumerate MCP_SCOPE tokens |
| 761 | Task | Not Started | 759 | Subtask: enumerate MCP_SCOPE tokens |

- WP 757, 758, 759 created **via the bridge** (`create_work_package`).
- WP 761 created **via direct API** with `_links.parent` (real child of 759).
- WP 760 created **via the bridge** with `parent_id` in the body — **silently became an orphan** (gap #1).

---

## Tool-by-tool results

### ✅ list_projects
- Returns all 7 projects (including the new Bridge Test, id 17).
- Sorted by name ascending.

### ✅ get_project
- `get_project("bridge-test")` → id 17, name "Bridge Test", active=true, public=false.
- Accepts identifier or numeric ID.

### ✅ list_work_packages
- Returns 5 WPs for bridge-test.
- **Parent relationships ARE shown** in the response (`_links.parent.title`).
- Sorted by updatedAt desc.

### ✅ get_work_package
- Returns full WP detail including lockVersion (needed for updates).
- Confirmed lockVersion 2 on WP 759 after prior update.

### ✅ create_work_package
- Successfully created Task (type 1), Milestone (type 2), Summary task (type 3).
- Accepts optional `description` (plain text) and `status_id`.
- **Cannot create subtasks** — no `parent_id` parameter (gap #1).

### ✅ update_work_package
- Renamed WP 759 subject successfully; lockVersion incremented 1→2.
- Requires `lock_version` (optimistic locking) — correct.

### ⚠️ update_wp_status — MECHANICALLY WORKS, BUT blocked by workflow config
- The tool correctly PATCHes the status link.
- **OpenProject rejects every transition tested** (Not Started→In progress, →In testing, →Developed) with HTTP 422:
  > "Status is invalid because no valid transition exists from old to new status for the current user's roles."
- This is an **OpenProject workflow/role configuration issue**, not a bridge bug — the apikey user's role has no allowed status transitions from "Not Started".
- **However**, the bridge wraps the 422 as an HTTP 500 "Unexpected error" (gap #2), hiding the real reason from the model/user.

### ✅ search_work_packages
- Subject text search works: `query="bridge"` → 3 matches (757, 758, 759).
- Uses OP filter `subject ~ "query"`.

### ✅ list_statuses
- Returns all 21 statuses with id, name, isClosed, color, isDefault, defaultDoneRatio.

### ✅ list_types
- Returns all 8 types: Task(1), Milestone(2), Summary task(3), Feature(4), Epic(5), User story(6), Bug(7), Request(8).

### ⚠️ list_meetings / get_meeting — not exercised
- No meetings exist in the test project; tools are implemented but untested in this run.

---

## Identified gaps

### Gap #1 — No subtask / parent linking (bridge limitation)
**Severity: High** — subtasks are a core project-management feature.

- `create_work_package` in `server.py` (line 216-235) has no `parent_id` parameter and never sets `_links.parent`.
- Passing `parent_id` in the request body is **silently ignored** (not in the input schema) → creates an orphan task.
- OpenProject's API fully supports parent linking via `_links.parent.href`.
- **Fix:** Add `parent_id` (optional, integer) to the `create_work_package` tool schema, and in `call_tool` set `payload["_links"]["parent"] = {"href": f"/api/v3/work_packages/{arguments['parent_id']}"}` when provided.

### Gap #2 — OpenProject 4xx errors are masked as HTTP 500 (bridge/mcpo limitation)
**Severity: Medium** — degrades AI agent decision-making.

- `server.py` `op_request()` (line 55-57) catches `httpx.HTTPStatusError` and `raise RuntimeError(...)`.
- mcpo translates the unhandled `RuntimeError` into an HTTP 500 with body `{"detail":{"message":"Unexpected error","error":"500: {OpenProject's actual message}"}}`.
- The real OpenProject error (422 validation, 409 conflict, 404 not found) is buried inside the `error` string instead of being the HTTP status.
- **Impact:** The AI model sees "Unexpected error" and must parse a nested string to understand why a call failed. For status-transition failures, the model cannot easily distinguish "bad status" from "server down."
- **Fix:** In `op_request`, re-raise as a structured exception that mcpo can pass through, or return the error JSON as the tool result (TextContent) instead of raising. At minimum, include the original status code in the message prefix.

### Gap #3 — No create_project tool (bridge limitation)
**Severity: Low-Medium** — projects are created infrequently.

- The bridge has `list_projects` and `get_project` but **no `create_project`**.
- The Bridge Test project had to be created via a direct `curl` to `/api/v3/projects` (which worked perfectly).
- **Fix:** Add a `create_project` tool: `POST /api/v3/projects` with `{name, identifier, description}`.

### Gap #4 — Project type expansion not exposed (bridge limitation)
**Severity: Low.**

- Only 3 types (Task, Milestone, Summary task) are enabled by default on new projects.
- Feature, Epic, User story, Bug, Request exist but are not enabled on the project.
- Attempting to PATCH `_links.types` with a comma-separated href list did not work (OpenProject expects the project type form endpoint).
- The bridge has no tool to manage project types.
- **Fix (if needed):** Add a `set_project_types` tool or document that type enabling must be done in the OpenProject admin UI.

---

## What works well

1. **End-to-end chain proven:** OWUI container → mcpo → server.py → OpenProject `/api/v3` — all 12 endpoints reachable.
2. **Auth works:** Basic `apikey` auth with forced `Host: projects.livesolutionsnow.com` header — no MCP_SCOPE complexity.
3. **Core CRUD:** create, read, list, search, update (subject) all work.
4. **Type/status discovery:** `list_types` and `list_statuses` give the model the IDs it needs to construct valid payloads.
5. **Hierarchy visibility:** `list_work_packages` shows parent/child relationships in the response.
6. **Optimistic locking:** `lock_version` is required and enforced for updates (409 on stale version).

---

## Recommended bridge improvements (priority order)

1. **Add `parent_id` to `create_work_package`** — enables subtask creation (gap #1).
2. **Surface OpenProject error status codes** — stop masking 4xx as 500 (gap #2).
3. **Add `create_project` tool** — enables full project lifecycle via AI (gap #3).
4. **Add `assignee_id` / `responsible_id` to `create_work_package` and `update_work_package`** — currently no way to assign work packages via the bridge.
5. **Add `priority_id` support** — not currently settable.
6. **Add `start_date` / `due_date` support** — not currently settable.
7. **Add `estimated_time` / `spent_time` support** — not currently settable.

---

## How to reproduce

```bash
# All via the mcpo bridge (as OpenWebUI would call it):
docker exec mcpo curl -s -X POST http://localhost:8000/openproject/list_types -H 'Content-Type: application/json' -d '{}'
docker exec mcpo curl -s -X POST http://localhost:8000/openproject/list_statuses -H 'Content-Type: application/json' -d '{}'
docker exec mcpo curl -s -X POST http://localhost:8000/openproject/create_work_package -H 'Content-Type: application/json' \
  -d '{"project_id":"bridge-test","subject":"My task","type_id":1,"description":"..."}'
docker exec mcpo curl -s -X POST http://localhost:8000/openproject/list_work_packages -H 'Content-Type: application/json' \
  -d '{"project_id":"bridge-test"}'
```