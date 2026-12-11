#!/usr/bin/env python3
"""
ClickUp → OpenProject migration utility.

Reads CLICKUP_API_TOKEN and OPENPROJECT_API_* credentials from environment,
walks a ClickUp Workspace → Space → Folder → List → Task hierarchy, and
creates matching Projects and Work Packages in OpenProject via API v3.

Run from /home/anthonyturgman/openproject with:
  docker compose exec -e CLICKUP_API_TOKEN -e OPENPROJECT_BASE_URL \
    -e OPENPROJECT_API_KEY web python3 /var/openproject/clickup-migration/migrate.py

Or load .env first:
  set -a; source .env; set +a
  python3 clickup-migration/migrate.py

Before first run, set the required environment variables:
  CLICKUP_API_TOKEN
  OPENPROJECT_BASE_URL (e.g. https://projects.livesolutionsnow.com)
  OPENPROJECT_API_KEY  (admin user's API key, created at My Account -> API access)
  CLICKUP_WORKSPACE_ID (optional; if omitted, lists available workspaces and exits)
  CLICKUP_SPACE_IDS    (comma-separated; if omitted, migrates all spaces)
  DRY_RUN              (set to "true" to preview without creating anything)
"""

import json
import os
import re
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any
from urllib.parse import urljoin, urlparse

import requests
from requests.adapters import HTTPAdapter, Retry


# ---------------------------------------------------------------------------
# Configuration from environment
# ---------------------------------------------------------------------------

CLICKUP_API_TOKEN = os.environ.get("CLICKUP_API_TOKEN", "").strip()
OPENPROJECT_BASE_URL = os.environ.get("OPENPROJECT_BASE_URL", "").rstrip("/")
OPENPROJECT_API_KEY = os.environ.get("OPENPROJECT_API_KEY", "").strip()
CLICKUP_WORKSPACE_ID = os.environ.get("CLICKUP_WORKSPACE_ID", "").strip()
CLICKUP_SPACE_IDS = [s.strip() for s in os.environ.get("CLICKUP_SPACE_IDS", "").split(",") if s.strip()]
DRY_RUN = os.environ.get("DRY_RUN", "").lower() in {"1", "true", "yes"}

REQUIRED = [CLICKUP_API_TOKEN, OPENPROJECT_BASE_URL, OPENPROJECT_API_KEY]
if not all(REQUIRED):
    print("Missing required env vars: CLICKUP_API_TOKEN, OPENPROJECT_BASE_URL, OPENPROJECT_API_KEY", file=sys.stderr)
    sys.exit(1)

if not CLICKUP_WORKSPACE_ID:
    print("CLICKUP_WORKSPACE_ID not set. Listing available workspaces...", file=sys.stderr)


# ---------------------------------------------------------------------------
# HTTP sessions with retries
# ---------------------------------------------------------------------------

clickup_session = requests.Session()
clickup_session.headers.update({
    "Authorization": CLICKUP_API_TOKEN,
    "Content-Type": "application/json",
})

op_session = requests.Session()
# OpenProject accepts the API key via HTTP Basic auth as user "apikey" and the
# token as the password. Using Basic auth also lets us inject an internal Host
# header when running through the local proxy container, which is required because
# Rails validates OPENPROJECT_HOST__NAME.
op_session.auth = ("apikey", OPENPROJECT_API_KEY)
op_session.headers.update({
    "Content-Type": "application/json",
    "Accept": "application/hal+json",
})
# Always send a Host header matching the canonical public hostname. This is
# necessary when OPENPROJECT_BASE_URL points at the internal proxy/web container.
_INTERNAL_HOST = urlparse(OPENPROJECT_BASE_URL).hostname
if _INTERNAL_HOST not in ("localhost", "127.0.0.1", "::1"):
    op_session.headers["Host"] = os.environ.get("OPENPROJECT_HOST__NAME", "projects.livesolutionsnow.com")
    # OpenProject is configured with OPENPROJECT_HTTPS=true; when calling the
    # internal container over plain HTTP, tell Rails the original protocol was HTTPS.
    op_session.headers["X-Forwarded-Proto"] = "https"

retries = Retry(total=3, backoff_factor=0.5, status_forcelist=[429, 500, 502, 503, 504])
clickup_session.mount("https://", HTTPAdapter(max_retries=retries))
op_session.mount("https://", HTTPAdapter(max_retries=retries))
# Also retry on HTTP when using the internal proxy.
op_session.mount("http://", HTTPAdapter(max_retries=retries))


# ---------------------------------------------------------------------------
# Logging helpers
# ---------------------------------------------------------------------------

def log(level: str, message: str):
    print(f"[{datetime.now(timezone.utc).isoformat()}] [{level}] {message}")


# ---------------------------------------------------------------------------
# ClickUp helpers
# ---------------------------------------------------------------------------

def cu_get(path: str, params: dict | None = None) -> dict | list:
    url = urljoin("https://api.clickup.com/api/v2/", path.lstrip("/"))
    resp = clickup_session.get(url, params=params, timeout=30)
    resp.raise_for_status()
    return resp.json()


def cu_get_paginated(path: str, list_key: str, params: dict | None = None) -> list[dict]:
    """Fetch all pages of a ClickUp list endpoint."""
    items: list[dict] = []
    page = 0
    params = params or {}
    while True:
        page_params = {**params, "page": page}
        data = cu_get(path, page_params)
        page_items = data.get(list_key, []) if isinstance(data, dict) else data
        items.extend(page_items)
        if len(page_items) < 100:
            break
        page += 1
        time.sleep(0.2)
    return items


# ---------------------------------------------------------------------------
# OpenProject helpers
# ---------------------------------------------------------------------------

def _op_url(path: str) -> str:
    return urljoin(OPENPROJECT_BASE_URL + "/", path.lstrip("/"))


def _check_op_error(resp: requests.Response, url: str) -> None:
    if resp.status_code >= 400:
        log("ERROR", f"{resp.request.method} {url} failed {resp.status_code}: {resp.text[:800]}")
    resp.raise_for_status()


def op_get(path: str, params: dict | None = None) -> dict:
    url = _op_url(path)
    resp = op_session.get(url, params=params, timeout=30)
    _check_op_error(resp, url)
    return resp.json()


def _dry_run_id() -> int:
    global _DRY_RUN_WP_ID
    _DRY_RUN_WP_ID += 1
    return _DRY_RUN_WP_ID


def op_post(path: str, payload: dict) -> dict:
    url = _op_url(path)
    if DRY_RUN:
        log("DRY", f"POST {url} -> {json.dumps(payload, default=str)[:500]}")
        return {"_type": "DryRun", "id": _dry_run_id()}
    resp = op_session.post(url, json=payload, timeout=60)
    _check_op_error(resp, url)
    return resp.json()


def op_patch(path: str, payload: dict) -> dict:
    url = _op_url(path)
    if DRY_RUN:
        log("DRY", f"PATCH {url} -> {json.dumps(payload, default=str)[:500]}")
        return {"_type": "DryRun", "id": _dry_run_id()}
    resp = op_session.patch(url, json=payload, timeout=60)
    _check_op_error(resp, url)
    return resp.json()


# ---------------------------------------------------------------------------
# OpenProject metadata cache
# ---------------------------------------------------------------------------

@dataclass
class OpMeta:
    statuses: dict[str, int] = field(default_factory=dict)
    priorities: dict[str, int] = field(default_factory=dict)
    types: dict[str, int] = field(default_factory=dict)
    users: dict[str, int] = field(default_factory=dict)  # email -> id


def load_op_meta() -> OpMeta:
    meta = OpMeta()
    statuses: dict = op_get("/api/v3/statuses")
    for item in statuses.get("_embedded", {}).get("elements", []):
        meta.statuses[item["name"].lower()] = item["id"]
    priorities: dict = op_get("/api/v3/priorities")
    for item in priorities.get("_embedded", {}).get("elements", []):
        meta.priorities[item["name"].lower()] = item["id"]
    types: dict = op_get("/api/v3/types")
    for item in types.get("_embedded", {}).get("elements", []):
        meta.types[item["name"].lower()] = item["id"]
    # Users: paginate through all active users. Requires admin permissions.
    offset = 1
    while True:
        try:
            page: dict = op_get("/api/v3/users", params={"pageSize": 100, "offset": offset})
        except requests.HTTPError as exc:
            if exc.response is not None and exc.response.status_code == 403:
                log("WARN", "OpenProject /api/v3/users returned 403; assignee mapping will rely on email addresses already known to the API key holder.")
                break
            raise
        elements = page.get("_embedded", {}).get("elements", [])
        for u in elements:
            if u.get("email"):
                meta.users[u["email"].lower()] = u["id"]
        if len(elements) < 100:
            break
        offset += 100
    log("INFO", f"OpenProject meta loaded: {len(meta.statuses)} statuses, {len(meta.priorities)} priorities, {len(meta.types)} types, {len(meta.users)} users")
    return meta


# ---------------------------------------------------------------------------
# Mapping helpers
# ---------------------------------------------------------------------------

CLICKUP_PRIORITY_TO_OP = {
    "1": "immediate",   # Urgent
    "2": "high",
    "3": "normal",
    "4": "low",
}


# ClickUp status name -> OpenProject status name (case-insensitive).
# This is project-specific; review and extend before each migration.
CLICKUP_STATUS_TO_OP = {
    "to do": "new",
    "planned": "to be scheduled",
    "in progress": "in progress",
    "in review": "in testing",
    "on-hold": "on hold",
    "onhold": "on hold",
    "cancelled": "rejected",
    "completed": "closed",
    "done": "closed",
}


def map_status(status_name: str, meta: OpMeta) -> int | None:
    if not status_name:
        return None
    normalized = status_name.lower().strip()
    op_name = CLICKUP_STATUS_TO_OP.get(normalized, normalized)
    return meta.statuses.get(op_name)


def map_priority(cu_priority: str | None, meta: OpMeta) -> int | None:
    if not cu_priority:
        return None
    name = CLICKUP_PRIORITY_TO_OP.get(str(cu_priority), "normal")
    return meta.priorities.get(name)


def map_type(default_task_type: str | None, meta: OpMeta, list_name: str = "") -> int | None:
    # Prefer explicit list-name-derived type (e.g. milestone lists), then the
    # ClickUp-supplied type, then sensible fallbacks. This ensures that a list
    # named "...Milestones" creates Milestone work packages even if ClickUp
    # reports the task type as "Task".
    ln = (list_name or "").lower()
    candidates: list[str | None] = []
    if "milestone" in ln:
        candidates.append("Milestone")
    candidates.append(default_task_type)
    candidates.extend(["Task", "Milestone", "Phase", "Feature", "Bug"])
    for candidate in candidates:
        if candidate:
            tid = meta.types.get(candidate.lower())
            if tid:
                return tid
    # Fallback: first type id
    return next(iter(meta.types.values()), None)


def ensure_user(email: str, meta: OpMeta, project_id: int | None = None) -> int | None:
    """Return existing OpenProject user id, or create a placeholder user.

    If project_id is provided, the user is also added as a project member so
    they can be assigned to work packages in that project.
    """
    email = email.lower().strip()
    if not email:
        return None
    if email in meta.users:
        uid = meta.users[email]
        if project_id and uid > 0:
            _ensure_project_member(project_id, uid)
        return uid

    if DRY_RUN:
        # Return a synthetic id so the mapping can be previewed.
        synthetic_id = -(len(meta.users) + 1)
        meta.users[email] = synthetic_id
        log("DRY", f"Would create placeholder user for {email} (synthetic id={synthetic_id})")
        return synthetic_id

    password = _random_password()
    payload = {
        "email": email,
        "login": _placeholder_login(email),
        "firstName": _placeholder_name(email)[0],
        "lastName": _placeholder_name(email)[1],
        "status": "active",
        "admin": False,
        "password": password,
        "passwordConfirmation": password,
    }
    try:
        result = op_post("/api/v3/users", payload)
        uid = result["id"]
        meta.users[email] = uid
        log("INFO", f"Created placeholder user {email} (id={uid})")
        if project_id:
            _ensure_project_member(project_id, uid)
        return uid
    except requests.HTTPError as exc:
        log("WARN", f"Could not create placeholder user for {email}: {exc}")
        return None


def _ensure_project_member(project_id: int, user_id: int) -> None:
    """Add user as a project member if they aren't already."""
    try:
        # Find existing membership
        memberships = op_get(
            "/api/v3/memberships",
            params={
                "filters": json.dumps([
                    {"project": {"operator": "=", "values": [str(project_id)]}},
                    {"principal": {"operator": "=", "values": [str(user_id)]}},
                ])
            },
        )
        if memberships.get("_embedded", {}).get("elements", []):
            return
        # Add membership with a default role. Role id 4 = "Member" in a default install.
        op_post("/api/v3/memberships", {
            "_links": {
                "project": {"href": f"/api/v3/projects/{project_id}"},
                "principal": {"href": f"/api/v3/users/{user_id}"},
                "roles": [{"href": "/api/v3/roles/4"}],
            }
        })
        log("INFO", f"Added user {user_id} as member of project {project_id}")
    except requests.HTTPError as exc:
        log("WARN", f"Could not add user {user_id} to project {project_id}: {exc}")


def _random_password() -> str:
    import secrets, string
    alphabet = string.ascii_letters + string.digits + "!@#$%^&*()-_=+[]{}|;:,.<>?"
    while True:
        pw = "".join(secrets.choice(alphabet) for _ in range(32))
        if (any(c.islower() for c in pw) and any(c.isupper() for c in pw)
                and any(c.isdigit() for c in pw) and any(c in "!@#$%^&*()-_=+[]{}|;:,.<>?" for c in pw)):
            return pw


def _unique_login(base: str) -> str:
    """Return a login that is not already present in OpenProject."""
    counter = 0
    candidate = base[:60]
    while True:
        try:
            op_get(f"/api/v3/users/{candidate}")
        except requests.HTTPError as exc:
            if exc.response is not None and exc.response.status_code == 404:
                return candidate
        # Exists; try next suffix.
        counter += 1
        suffix = f"_{counter}"
        candidate = f"{base[:60 - len(suffix)]}{suffix}"


def _placeholder_login(email: str) -> str:
    local = email.split("@")[0].lower()
    local = re.sub(r"[^a-z0-9_\-.]", "_", local)
    return _unique_login(local[:60] or "imported")


def _placeholder_name(email: str) -> tuple[str, str]:
    local = email.split("@")[0]
    parts = re.split(r"[._\-]", local)
    parts = [p.capitalize() for p in parts if p]
    if len(parts) >= 2:
        return parts[0], " ".join(parts[1:])
    if len(parts) == 1:
        return parts[0], "(Imported)"
    return "(Imported)", "(Imported)"


def map_assignees(cu_assignees: list[dict], meta: OpMeta, project_id: int | None = None) -> list[int]:
    """Map all ClickUp assignees to OpenProject user ids, creating placeholders as needed."""
    op_ids: list[int] = []
    seen = set()
    for assignee in cu_assignees:
        if not isinstance(assignee, dict):
            continue
        email = (assignee.get("email") or "").strip().lower()
        if not email:
            continue
        uid = ensure_user(email, meta, project_id)
        if uid and uid not in seen:
            op_ids.append(uid)
            seen.add(uid)
    return op_ids


def map_assignee(cu_assignees: list[int], cu_members: dict[int, dict], meta: OpMeta) -> int | None:
    for uid in cu_assignees:
        member = cu_members.get(uid)
        if member and member.get("email"):
            op_id = meta.users.get(member["email"].lower())
            if op_id:
                return op_id
    return None


def ms_to_iso(ms: int | str | None) -> str | None:
    if not ms:
        return None
    try:
        ms_int = int(ms)
    except (TypeError, ValueError):
        return None
    if not ms_int:
        return None
    return datetime.fromtimestamp(ms_int / 1000, tz=timezone.utc).date().isoformat()


def duration_to_iso(ms: int | str | None) -> str | None:
    if not ms:
        return None
    try:
        ms_int = int(ms)
    except (TypeError, ValueError):
        return None
    if not ms_int:
        return None
    hours = ms_int / 1000 / 60 / 60
    return f"PT{hours:.2f}H"


def sanitize_identifier(name: str) -> str:
    """Create a valid OpenProject project identifier."""
    base = re.sub(r"[^a-zA-Z0-9_-]", "-", name).lower().strip("-")
    return base[:30] or "project"


# ---------------------------------------------------------------------------
# ClickUp data loading
# ---------------------------------------------------------------------------

def load_clickup_workspace() -> dict:
    teams: dict = cu_get("/team")  # type: ignore[assignment]
    workspaces = teams.get("teams", [])
    if not workspaces:
        raise RuntimeError("No ClickUp workspaces accessible with this token")
    if not CLICKUP_WORKSPACE_ID:
        print("Available ClickUp workspaces:")
        for w in workspaces:
            print(f"  {w['id']}: {w['name']}")
        sys.exit(0)
    for w in workspaces:
        if str(w["id"]) == CLICKUP_WORKSPACE_ID:
            return w
    raise RuntimeError(f"Workspace {CLICKUP_WORKSPACE_ID} not found")


def load_clickup_members(workspace_id: str) -> dict[int, dict]:
    # ClickUp returns workspace members under data["team"]["members"].
    data: dict = cu_get(f"/team/{workspace_id}")  # type: ignore[assignment]
    team = data.get("team", {})
    members = {}
    for member in team.get("members", []):
        user = member.get("user", {})
        members[user.get("id")] = {
            "id": user.get("id"),
            "email": user.get("email"),
            "username": user.get("username"),
            "display_name": f"{user.get('first_name','')} {user.get('last_name','')}".strip(),
        }
    log("INFO", f"Loaded {len(members)} ClickUp workspace members")
    return members


# ---------------------------------------------------------------------------
# Migration functions
# ---------------------------------------------------------------------------

def create_or_get_project(name: str, description: str = "", parent_id: int | None = None) -> int:
    identifier = sanitize_identifier(name)
    # Try to find existing project by identifier
    try:
        existing: dict = op_get(f"/api/v3/projects/{identifier}")
        log("INFO", f"Using existing project '{name}' ({identifier})")
        return existing["id"]
    except requests.HTTPError as e:
        if e.response is not None and e.response.status_code != 404:
            raise

    payload: dict[str, Any] = {
        "name": name,
        "identifier": identifier,
        "description": {
            "format": "markdown",
            "raw": description or f"Migrated from ClickUp: {name}",
        },
    }
    if parent_id:
        payload["_links"] = {
            "parent": {"href": f"/api/v3/projects/{parent_id}"},
        }
    result = op_post("/api/v3/projects", payload)
    log("INFO", f"Created project '{name}' (id={result['id']})")
    return result["id"]


# ClickUp custom field names that should be appended to the work package description.
CUSTOM_FIELDS_TO_DESCRIBE = {
    "BASELINE_due_date",
    "BASELINE_duration",
    "BASELINE_start_date",
    "BASELINE_status",
    "Original Due Date",
    "Progress",
    "Project Health",
    "Task Level",
    "Vendor/Contractor",
    "Days Overdue",
    "Estimated Hours",
    "Progress (Auto)",
}


def _format_custom_field_value(cf: dict) -> str | None:
    raw = cf.get("value")
    if raw is None or raw == "":
        return None
    # Some values are dicts/arrays; pretty-print them.
    if isinstance(raw, (dict, list)):
        return json.dumps(raw, default=str)
    return str(raw)


def _append_custom_fields_to_description(task: dict, desc: str) -> str:
    fields = task.get("custom_fields", []) or []
    lines = []
    for cf in fields:
        name = cf.get("name")
        if name not in CUSTOM_FIELDS_TO_DESCRIBE:
            continue
        value = _format_custom_field_value(cf)
        if value is not None:
            lines.append(f"- **{name}:** {value}")
    if lines:
        desc += "\n\n**ClickUp custom fields:**\n" + "\n".join(lines)
    return desc


def create_work_package(task: dict, project_id: int, cu_members: dict[int, dict], meta: OpMeta, list_name: str = "") -> int:
    cu_name = task.get("name", "Untitled task")
    cu_desc = task.get("markdown_description") or task.get("description") or ""
    cu_desc = _append_custom_fields_to_description(task, cu_desc)
    # Append original ClickUp URL for traceability
    cu_url = task.get("url", "")
    if cu_url:
        cu_desc += f"\n\n*[Original ClickUp task]({cu_url})*"

    payload: dict[str, Any] = {
        "subject": cu_name[:255],
        "description": {"format": "markdown", "raw": cu_desc},
        "_links": {
            "project": {"href": f"/api/v3/projects/{project_id}"},
        },
    }

    # Type: milestone list -> Milestone type
    type_id = map_type(task.get("type", {}).get("name") if isinstance(task.get("type"), dict) else None, meta, list_name)
    if type_id:
        payload["_links"]["type"] = {"href": f"/api/v3/types/{type_id}"}

    # Status
    status_name = task.get("status", {}).get("status") if isinstance(task.get("status"), dict) else None
    status_id = map_status(status_name, meta) if status_name else None
    if status_id:
        payload["_links"]["status"] = {"href": f"/api/v3/statuses/{status_id}"}

    # Priority
    priority_id = map_priority(task.get("priority"), meta)
    if priority_id:
        payload["_links"]["priority"] = {"href": f"/api/v3/priorities/{priority_id}"}

    # Dates
    start = ms_to_iso(task.get("start_date"))
    due = ms_to_iso(task.get("due_date"))
    if start:
        payload["startDate"] = start
    if due:
        payload["dueDate"] = due

    # Estimated time
    est = duration_to_iso(task.get("time_estimate"))
    if est:
        payload["estimatedTime"] = est

    # Percentage done
    cu_percent = task.get("percent_completed")
    if isinstance(cu_percent, (int, float)):
        payload["percentageDone"] = int(cu_percent)

    # Assignees: OpenProject supports a single assignee. Create placeholders for
    # all unknown assignees, then use the first one and log any extras.
    cu_assignees = task.get("assignees", []) or []
    op_assignee_ids = map_assignees(cu_assignees, meta, project_id)
    if op_assignee_ids:
        payload["_links"]["assignee"] = {"href": f"/api/v3/users/{op_assignee_ids[0]}"}
        if len(op_assignee_ids) > 1:
            log("INFO", f"Task '{cu_name[:60]}' had {len(cu_assignees)} assignees; mapped first={op_assignee_ids[0]}, extra={op_assignee_ids[1:]}")

    result = op_post(f"/api/v3/projects/{project_id}/work_packages", payload)
    log("INFO", f"Created work package '{cu_name[:60]}' (id={result['id']})")
    return result["id"]


# Counter used to generate stable synthetic IDs during DRY_RUN so parent/child
# relationships can be previewed without real OpenProject IDs.
_DRY_RUN_WP_ID: int = 0


def set_parent_child_relations(task: dict, created_wp_id: int, wp_by_clickup_id: dict[str, int], meta: OpMeta):
    """Update parent relationship after all work packages have been created.

    OpenProject does not allow a non-milestone work package to have a milestone
    parent, so skip parent assignment in that case.
    """
    parent_id = task.get("parent")
    if not parent_id:
        return
    op_parent_id = wp_by_clickup_id.get(str(parent_id))
    # In DRY_RUN op_post returns id 0, which is a valid entry but falsy.
    # Treat missing only when the key is absent (None).
    if op_parent_id is None:
        log("WARN", f"ClickUp parent {parent_id} not found in migrated set for WP {created_wp_id}")
        return

    # Determine the child's type so we can detect milestone-parent conflicts.
    try:
        child = op_get(f"/api/v3/work_packages/{created_wp_id}")
        lock_version = child["lockVersion"]
        child_type_id = int(child.get("_embedded", {}).get("type", {}).get("id", 0))
    except requests.HTTPError as exc:
        log("WARN", f"Could not load WP {created_wp_id} for parent update: {exc}")
        return

    # Determine the parent's type.
    try:
        parent = op_get(f"/api/v3/work_packages/{op_parent_id}")
        parent_type_id = int(parent.get("_embedded", {}).get("type", {}).get("id", 0))
    except requests.HTTPError as exc:
        log("WARN", f"Could not load parent WP {op_parent_id}: {exc}")
        return

    if parent_type_id == meta.types.get("milestone"):
        log("INFO", f"Skipping parent assignment for WP {created_wp_id}: parent {op_parent_id} is a milestone")
        return

    op_patch(f"/api/v3/work_packages/{created_wp_id}", {
        "lockVersion": lock_version,
        "_links": {"parent": {"href": f"/api/v3/work_packages/{op_parent_id}"}}
    })
    log("INFO", f"Set parent of WP {created_wp_id} -> {op_parent_id}")


def migrate_space(space: dict, cu_members: dict[int, dict], meta: OpMeta, parent_project_id: int | None = None) -> int:
    log("INFO", f"Migrating Space: {space.get('name')} ({space.get('id')})")
    project_id = create_or_get_project(space["name"], space.get("features", {}).get("due_dates", {}).get("description", ""), parent_project_id)

    wp_by_clickup_id: dict[str, int] = {}

    # Folders
    folders_resp = cu_get(f"/space/{space['id']}/folder")
    folders = folders_resp.get("folders", []) if isinstance(folders_resp, dict) else folders_resp
    for folder in folders:
        folder_project_id = create_or_get_project(folder["name"], f"Folder migrated from ClickUp: {folder.get('name')}", project_id)
        lists = cu_get_paginated(f"/folder/{folder['id']}/list", "lists")
        for lst in lists:
            migrate_list(lst, folder_project_id, cu_members, meta, wp_by_clickup_id)

    # Folderless lists
    folderless_lists = cu_get_paginated(f"/space/{space['id']}/list", "lists")
    for lst in folderless_lists:
        migrate_list(lst, project_id, cu_members, meta, wp_by_clickup_id)

    # Set parent/child relationships in a second pass
    for cu_id, op_id in wp_by_clickup_id.items():
        # Re-fetch task to get parent field (ClickUp API includes it on individual GET)
        task: dict = cu_get(f"/task/{cu_id}")  # type: ignore[assignment]
        set_parent_child_relations(task, op_id, wp_by_clickup_id, meta)

    return project_id


def migrate_list(lst: dict, project_id: int, cu_members: dict[int, dict], meta: OpMeta, wp_by_clickup_id: dict[str, int]):
    list_name = lst.get("name", "")
    log("INFO", f"  Migrating List: {list_name} ({lst.get('id')})")
    tasks = cu_get_paginated(f"/list/{lst['id']}/task", "tasks", params={"subtasks": "true"})
    # Some parent tasks may not be returned by the list endpoint (e.g. closed/legacy).
    # Explicitly fetch any parents referenced by subtasks and migrate them first.
    parent_ids: set[str] = set()
    for task in tasks:
        parent_id = task.get("parent")
        if parent_id:
            parent_ids.add(str(parent_id))
    existing_ids = {str(t["id"]) for t in tasks}
    missing_parents = parent_ids - existing_ids
    for parent_id in missing_parents:
        try:
            parent_task: dict = cu_get(f"/task/{parent_id}")  # type: ignore[assignment]
            log("INFO", f"  Migrating missing parent task {parent_id} ({parent_task.get('name')}) for list {list_name}")
            op_id = create_work_package(parent_task, project_id, cu_members, meta, list_name)
            wp_by_clickup_id[str(parent_task["id"])] = op_id
        except requests.HTTPError as exc:
            log("WARN", f"Could not fetch parent task {parent_id}: {exc}")
    for task in tasks:
        op_id = create_work_package(task, project_id, cu_members, meta, list_name)
        wp_by_clickup_id[str(task["id"])] = op_id


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    log("INFO", f"Starting ClickUp → OpenProject migration (DRY_RUN={DRY_RUN})")
    workspace = load_clickup_workspace()
    workspace_id = str(workspace["id"])
    log("INFO", f"Using ClickUp workspace: {workspace['name']} ({workspace_id})")

    cu_members = load_clickup_members(workspace_id)
    meta = load_op_meta()

    spaces = cu_get_paginated(f"/team/{workspace_id}/space", "spaces")
    if CLICKUP_SPACE_IDS:
        spaces = [s for s in spaces if str(s["id"]) in CLICKUP_SPACE_IDS]
    log("INFO", f"Spaces to migrate: {len(spaces)}")

    for space in spaces:
        migrate_space(space, cu_members, meta)

    log("INFO", "Migration complete")


if __name__ == "__main__":
    main()
