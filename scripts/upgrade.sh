#!/bin/bash
# Hardened OpenProject upgrade orchestrator.
#
# Goals:
#   * Never lose data (backup before any mutation)
#   * Preserve formatting/style (custom plugin / CSS / initializer checks)
#   * Allow dry-run preview of upstream changes
#   * Roll back automatically if post-upgrade health checks fail
#
# Usage:
#   ./scripts/upgrade.sh [OPTIONS]
#
# Options:
#   --dry-run       Fetch upstream changes, show diff, but do not modify anything.
#   --no-pull       Skip `git pull` (useful when testing local changes).
#   --restore-only  Only restore the most recent backup and restart (rollback mode).

set -e
set -o pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_BASE="docker compose"
CONTROL_COMPOSE="${COMPOSE_BASE} -f docker-compose.yml -f docker-compose.control.yml"
DRY_RUN=false
NO_PULL=false
RESTORE_ONLY=false
FAILED=false
BACKUP_TIMESTAMP=""

# Captured before any mutation so a rollback can restore the exact image the
# stack was running before the upgrade.
PREV_TAG=""
PREV_WEB_IMAGE=""

usage() {
  echo "Usage: $(basename "$0") [--dry-run] [--no-pull] [--restore-only]"
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=true ;;
    --no-pull) NO_PULL=true ;;
    --restore-only) RESTORE_ONLY=true ;;
    -h|--help) usage ;;
    *) echo "Unknown option: $1" >&2; usage ;;
  esac
  shift
done

cd "$PROJECT_ROOT"

log() {
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
}

# Report a failure and return non-zero. This does NOT exit the script: the
# caller decides whether to continue, roll back, or abort. Every function
# that calls fail() must propagate the non-zero status, otherwise the
# `if ! phase; then rollback` wrappers in main() never fire and a broken
# upgrade silently "succeeds" (this is exactly how a failed post-upgrade
# health check used to skip the rollback entirely).
fail() {
  log "ERROR: $*" >&2
  FAILED=true
  return 1
}

docker_compose_config_ok() {
  log "Verifying Docker Compose configuration merge..."
  if ! ${COMPOSE_BASE} config > /dev/null; then
    fail "Merged compose configuration is invalid. Fix docker-compose.override.yml before continuing."
    return 1
  fi
}

capture_pre_upgrade_state() {
  log "=== CAPTURE PRE-UPGRADE STATE ==="
  # The rollback target must be the version that is ACTUALLY RUNNING, not the
  # tag in .env. The tag is pinned to the new version before the upgrade runs
  # (that is the whole point of pinning it), so reading .env here would make a
  # rollback restore the old database but boot the NEW code against it.
  local running_version
  running_version="$(docker compose exec -T web cat /app/PRODUCT_VERSION 2>/dev/null | tr -d '[:space:]' || true)"
  running_version="${running_version#v}"
  if [ -z "$running_version" ]; then
    fail "Could not determine the running OpenProject version; refusing to upgrade without a known rollback target"
    return 1
  fi
  # Map the running version back to its upstream base tag so a rebuild during
  # rollback pulls the matching pristine upstream image.
  PREV_TAG="${running_version}-slim"
  PREV_WEB_IMAGE="$(docker inspect openproject-web-1 --format '{{.Image}}' 2>/dev/null || echo unknown)"
  log "Running OpenProject version: ${running_version}"
  log "Rollback base tag: ${PREV_TAG}"
  log "Pre-upgrade web image ID: ${PREV_WEB_IMAGE}"
  # Record the image the stack is running right now. Rollback re-tags it under
  # the namespaced image name and starts it with --no-build, so the rollback
  # does not depend on rebuilding or on network access to a registry.
  if [ -n "$PREV_WEB_IMAGE" ] && [ "$PREV_WEB_IMAGE" != "unknown" ]; then
    if docker image inspect "$PREV_WEB_IMAGE" > /dev/null 2>&1; then
      docker tag "$PREV_WEB_IMAGE" "openproject-livesolutions/openproject:${PREV_TAG}" || true
      log "Tagged pre-upgrade image as openproject-livesolutions/openproject:${PREV_TAG}"
    else
      log "WARNING: pre-upgrade image ${PREV_WEB_IMAGE} is no longer present locally; rollback will need to rebuild it."
    fi
  fi
}

pre_upgrade_backup() {
  log "=== PRE-UPGRADE BACKUP ==="
  ${CONTROL_COMPOSE} build || { fail "Failed to build control plane"; return 1; }
  ${CONTROL_COMPOSE} run --rm backup || { fail "Backup failed"; return 1; }
  BACKUP_TIMESTAMP="$(ls -1 backups | grep -E '^[0-9]+-manifest\.txt$' | sort -n | tail -1 | cut -d- -f1)"
  if [ -z "$BACKUP_TIMESTAMP" ]; then
    fail "Backup completed but no manifest was written"
    return 1
  fi
  log "Backup timestamp: ${BACKUP_TIMESTAMP}"

  # Guard against the silent failure mode where the control plane archives an
  # empty host path instead of the real named volume: the physical DB backup
  # must contain a PG_VERSION file and be substantially larger than a stub.
  local pgdata_file="backups/${BACKUP_TIMESTAMP}-pgdata.tar.gz"
  if [ ! -s "$pgdata_file" ]; then
    fail "Physical backup ${pgdata_file} is missing or empty"
    return 1
  fi
  local pgdata_bytes
  pgdata_bytes="$(stat -c %s "$pgdata_file" 2>/dev/null || echo 0)"
  if [ "$pgdata_bytes" -lt 1048576 ]; then
    fail "Physical backup ${pgdata_file} is only ${pgdata_bytes} bytes — the control plane is not archiving the real database volume"
    return 1
  fi
  # Extract the archived cluster version. Do NOT pipe into `grep -q` here:
  # with `set -o pipefail`, grep exiting early on a match sends SIGPIPE to
  # the upstream stage, which makes the whole pipeline report failure.
  local archived_pg_version
  archived_pg_version="$(zcat "$pgdata_file" 2>/dev/null | tar xOf - ./PG_VERSION 2>/dev/null | tr -d '[:space:]' || true)"
  if [ -z "$archived_pg_version" ]; then
    fail "Physical backup ${pgdata_file} contains no PG_VERSION — not a restorable PostgreSQL cluster"
    return 1
  fi
  log "Verified physical backup: ${pgdata_bytes} bytes, archived PG_VERSION=${archived_pg_version}"
}

pull_upstream() {
  log "=== FETCH UPSTREAM CHANGES ==="
  if [ "$NO_PULL" = true ]; then
    log "Skipping git pull (--no-pull)."
    return 0
  fi

  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would run: git fetch origin stable/17"
    git fetch origin stable/17 || { fail "git fetch failed"; return 1; }
    log "[DRY-RUN] Upstream diff preview:"
    git diff HEAD...origin/stable/17 --stat || true
    git diff HEAD...origin/stable/17 -- docker-compose.yml docker-compose.control.yml control/ .env.example README.md || true
    return 0
  fi

  # Stash local customisations that are not in git before pulling, then re-apply.
  # Only stash files that are tracked upstream so we don't stash our own custom dirs.
  local stash_files=(docker-compose.override.yml proxy/Caddyfile .env)
  local stashed=false
  for f in "${stash_files[@]}"; do
    if [ -f "$f" ] && ! git ls-files --error-unmatch "$f" > /dev/null 2>&1; then
      log "Preserving local file: $f (will restore after pull)"
    fi
  done

  # Store a copy of critical local files in /tmp in case git pull overwrites them.
  cp docker-compose.override.yml /tmp/op-docker-compose.override.yml.pre-pull.$$
  cp .env /tmp/op-env.pre-pull.$$

  git fetch origin stable/17 || { fail "git fetch failed"; return 1; }

  # Try a clean merge first; if it fails, abort and leave repo untouched.
  if ! git merge --no-commit --no-ff origin/stable/17; then
    git merge --abort 2> /dev/null || true
    cp /tmp/op-docker-compose.override.yml.pre-pull.$$ docker-compose.override.yml
    cp /tmp/op-env.pre-pull.$$ .env
    fail "Automatic merge of upstream changes failed. Resolve manually before re-running."
    return 1
  fi

  # Restore local override files if upstream overwrote them.
  if [ -f /tmp/op-docker-compose.override.yml.pre-pull.$$ ]; then
    cp /tmp/op-docker-compose.override.yml.pre-pull.$$ docker-compose.override.yml
    log "Restored docker-compose.override.yml after merge"
  fi
  if [ -f /tmp/op-env.pre-pull.$$ ]; then
    cp /tmp/op-env.pre-pull.$$ .env
    log "Restored .env after merge"
  fi
}

# `git merge --no-commit` leaves the repository in a MERGING state with the
# upstream changes staged but uncommitted. If the upgrade then fails, the
# next `git pull`/`git merge` would refuse with "you have not concluded your
# merge". Commit the merge once the upgraded stack is healthy, and abort it
# if we roll back.
finalize_merge() {
  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would commit the upstream merge."
    return 0
  fi
  if [ ! -f .git/MERGE_HEAD ]; then
    return 0
  fi
  log "=== FINALIZE UPSTREAM MERGE ==="
  git commit --no-edit -m "merge: upstream stable/17" || { fail "Could not commit the upstream merge"; return 1; }
  log "Committed upstream merge: $(git rev-parse --short HEAD)"
}

abort_merge() {
  if [ ! -f .git/MERGE_HEAD ]; then
    return 0
  fi
  log "Aborting upstream merge (rolling back)."
  git merge --abort 2>/dev/null || true
}

pre_upgrade_feature_check() {
  log "=== PRE-UPGRADE FEATURE / COMPATIBILITY CHECK ==="
  ./scripts/feature-check.sh || { fail "Pre-upgrade feature/compatibility check failed"; return 1; }
}

post_upgrade_feature_check() {
  log "=== POST-UPGRADE FEATURE / COMPATIBILITY CHECK ==="
  ./scripts/feature-check.sh || { fail "Post-upgrade feature/compatibility check failed"; return 1; }
}

verify_custom_files() {
  log "=== VERIFY CUSTOM FILES PRESENT ==="
  local files=(
    "custom-plugin/openproject-livesolutions/app/assets/stylesheets/livesolutions/theme.css"
    "custom-plugin/openproject-livesolutions/openproject-livesolutions.gemspec"
    "custom-plugin/openproject-request-portal/openproject-request-portal.gemspec"
    "openproject-config/initializers/cloudflare_access_auth.rb"
    "openproject-config/initializers/community_unlock.rb"
    "openproject-config/initializers/ls_user_provisioning.rb"
    "scripts/provision-ls-global-role.sh"
    "proxy/Caddyfile"
    "smtp-relay/relay.py"
  )
  for f in "${files[@]}"; do
    if [ ! -f "$f" ]; then
      fail "Customisation missing after update: $f"
      return 1
    fi
    log "OK: $f"
  done
}

run_upgrade() {
  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would run database upgrade container if PG major version changed."
    return 0
  fi

  log "=== DATABASE UPGRADE (if needed) ==="
  # The upgrade script exits 0 when current PG version == target version.
  ${CONTROL_COMPOSE} run --rm upgrade || { fail "Database upgrade failed"; return 1; }
}

# Bring the stack down before the physical backup and the pg_upgrade step.
# Both require exclusive access to PGDATA: tarring a live cluster yields an
# inconsistent copy, and pg_upgrade rewrites the data directory in place.
stop_stack() {
  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would stop the stack for a consistent backup."
    return 0
  fi

  log "=== STOP STACK (consistent backup + safe pg_upgrade) ==="
  ${COMPOSE_BASE} down || true
  log "Stack stopped."
}

# The watchdog recovers a downed stack by running `compose up -d`, which would
# race the upgrade and start the previous image. Pause it for the duration.
#
# Two mechanisms, because either alone has a hole:
#
#  1. A marker file. The watchdog checks it on every cycle and skips recovery
#     while it exists. This survives the watchdog being restarted by any other
#     cause (daemon restart, `docker restart`, a human) during the upgrade.
#
#  2. Stopping the watchdog container. The marker check only works if the
#     running watchdog process has the pause logic compiled in. A shell parses
#     a script into memory when it starts, so editing watchdog-loop.sh on disk
#     does NOT change what an already-running watchdog executes — it keeps
#     running the old code until it is restarted. Stopping the container
#     removes the race unconditionally.
#
# The container is restarted on resume, which also picks up any newer version
# of watchdog-loop.sh from the bind mount.
pause_watchdog() {
  PAUSE_FILE="${PROJECT_ROOT}/state/.upgrade-in-progress"
  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would pause the watchdog via ${PAUSE_FILE} and by stopping the container."
    return 0
  fi
  mkdir -p "$(dirname "$PAUSE_FILE")"
  # started_epoch lets the watchdog detect a stale marker (e.g. an upgrade
  # that was SIGKILLed) and resume recovery instead of staying paused forever.
  printf 'started=%s\nstarted_epoch=%s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date -u +%s)" > "$PAUSE_FILE"
  # Stop (not pause) the watchdog so it cannot run a recovery cycle during the
  # upgrade window. `docker stop` also stops the restart policy from bringing
  # it straight back.
  if docker ps --format '{{.Names}}' | grep -Fxq 'openproject-watchdog'; then
    docker stop openproject-watchdog > /dev/null 2>&1 || true
    log "Watchdog container stopped."
  else
    log "Watchdog container was not running."
  fi
  log "Watchdog paused (${PAUSE_FILE})."
}

resume_watchdog() {
  PAUSE_FILE="${PROJECT_ROOT}/state/.upgrade-in-progress"
  if [ -f "$PAUSE_FILE" ]; then
    rm -f "$PAUSE_FILE"
  fi
  # Only restart it if we stopped it in pause_watchdog; a watchdog that was
  # already down for another reason should stay down.
  if docker ps -a --format '{{.Names}}' | grep -Fxq 'openproject-watchdog'; then
    if [ "$(docker inspect -f '{{.State.Running}}' openproject-watchdog 2>/dev/null)" != "true" ]; then
      docker start openproject-watchdog > /dev/null 2>&1 || true
      log "Watchdog container restarted."
    fi
  fi
  log "Watchdog resumed."
}

restart_stack() {
  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would run: docker compose up -d --build --pull always"
    return 0
  fi

  log "=== RESTART STACK ==="
  ${COMPOSE_BASE} up -d --build --pull always || { fail "Stack restart failed"; return 1; }
}

post_upgrade_health() {
  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would run post-upgrade health checks."
    return 0
  fi

  log "=== POST-UPGRADE HEALTH CHECKS ==="
  ./scripts/health-check.sh || { fail "Post-upgrade health checks failed"; return 1; }
}

reapply_global_roles() {
  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would re-apply the 'LiveSolutions User' global role to staff accounts."
    return 0
  fi

  log "=== RE-APPLY GLOBAL ROLES (staff accounts) ==="
  ./scripts/provision-ls-global-role.sh || { fail "Global role provisioning failed"; return 1; }
}

rollback() {
  log "=== ROLLBACK ==="
  local rb_failed=false
  if [ -z "$BACKUP_TIMESTAMP" ]; then
    log "No backup timestamp recorded; attempting to restore latest backup."
  fi
  abort_merge
  ${CONTROL_COMPOSE} down || true
  RESTORE_TIMESTAMP="${BACKUP_TIMESTAMP}" ${CONTROL_COMPOSE} run --rm restore || { fail "Rollback restore failed"; rb_failed=true; }
  # Restore the previous image pin so a rollback does not silently run the new
  # (possibly broken) version against the restored database.
  if [ -n "$PREV_TAG" ]; then
    log "Restoring previous image tag: ${PREV_TAG}"
    sed -i "s|^TAG=.*|TAG=${PREV_TAG}|" .env
    log "Previous web image ID was ${PREV_WEB_IMAGE}"
  fi
  # Start the exact image that was running before the upgrade. --no-build keeps
  # the rollback from rebuilding (which would need a registry pull and could
  # fail on its own); the image was re-tagged in capture_pre_upgrade_state.
  ${COMPOSE_BASE} up -d --no-build || { fail "Rollback restart failed"; rb_failed=true; }
  if [ "$rb_failed" = true ]; then
    log "Rollback completed WITH ERRORS. The stack may not be serving."
    return 1
  fi
  log "Rollback complete. Investigate before trying another upgrade."
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

if [ "$RESTORE_ONLY" = true ]; then
  log "=== RESTORE-ONLY MODE ==="
  capture_pre_upgrade_state
  pause_watchdog
  ${CONTROL_COMPOSE} down || true
  ${CONTROL_COMPOSE} run --rm restore || { fail "Restore failed"; exit 1; }
  # Restart on the image that was running before the restore, so a restored
  # (older) database is not booted by newer application code.
  if [ -n "$PREV_TAG" ]; then
    sed -i "s|^TAG=.*|TAG=${PREV_TAG}|" .env
    log "Restoring previous image tag: ${PREV_TAG}"
  fi
  ${COMPOSE_BASE} up -d --no-build || { fail "Restart after restore failed"; exit 1; }
  ./scripts/provision-ls-global-role.sh || { fail "Global role provisioning failed"; exit 1; }
  ./scripts/health-check.sh
  resume_watchdog
  exit 0
fi

# Ensure all customisations are committed/stashed or at least present before mutating.
# These run BEFORE anything is mutated, so a failure here aborts cleanly with
# no rollback required (the stack is still up and untouched).
verify_custom_files
docker_compose_config_ok
pre_upgrade_feature_check
capture_pre_upgrade_state

# Pause the watchdog before the stack goes down, and bring it back at the end.
pause_watchdog
trap 'resume_watchdog' EXIT

# The physical backup and the pg_upgrade step both need exclusive access to
# PGDATA, so the stack comes down first.
stop_stack

# If the backup fails, nothing has been mutated yet — there is no database to
# restore. Bring the stack back up on its current image and abort. Without
# this, a failed backup would leave the whole stack down.
if ! pre_upgrade_backup; then
  log "Backup failed; no data was mutated. Bringing the stack back up."
  ${COMPOSE_BASE} up -d --no-build || log "WARNING: could not bring the stack back up"
  exit 1
fi

# If anything after this point fails, attempt rollback.
if ! pull_upstream; then
  rollback
  exit 1
fi

if ! run_upgrade; then
  rollback
  exit 1
fi

if ! restart_stack; then
  rollback
  exit 1
fi

if ! reapply_global_roles; then
  rollback
  exit 1
fi

if ! post_upgrade_health; then
  rollback
  exit 1
fi

if ! post_upgrade_feature_check; then
  rollback
  exit 1
fi

# The upstream merge is only committed once the upgraded stack has proven
# healthy. If this fails the merge is left staged but the stack is fine, so
# report it without rolling back the database.
if ! finalize_merge; then
  log "WARNING: could not commit the upstream merge. The upgrade itself succeeded;"
  log "         resolve the merge state manually with 'git commit' or 'git merge --abort'."
fi

resume_watchdog

log "=== UPGRADE COMPLETE ==="
if [ "$DRY_RUN" = true ]; then
  log "Dry-run finished. No changes were made."
else
  log "OpenProject upgraded successfully."
fi
