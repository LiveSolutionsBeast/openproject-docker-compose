#!/bin/sh
# OpenProject Watchdog
# -------------------
# Loops forever, checking every WATCHDOG_INTERVAL_SECONDS whether all required
# OpenProject services are in the "running" state. If any are missing, runs
# `docker compose up -d` to bring the stack back.
#
# Why this exists: Docker's restart: unless-stopped policy restarts crashed
# containers, but if the whole stack is brought down with `docker compose down`
# (e.g. by a misclick, a reboot with no systemd unit, or a Docker daemon
# restart), nothing brings it back. The watchdog is the layer above restart
# policy that handles "everything is down".
#
# The watchdog itself is brought up by `docker compose up -d` once it is
# declared in the override file; thereafter its `restart: unless-stopped`
# keeps it alive across the host's lifecycle.
#
# Strict mode is intentionally OFF (no `set -e`): a non-zero `docker compose ps`
# is precisely the failure mode we want to recover from, and we must never let
# the watchdog crash. We trap signals so a `docker compose down` of the
# watchdog itself leaves a clean log line.
#
# Configuration via env (set in docker-compose.override.yml):
#   WATCHDOG_INTERVAL_SECONDS  default 300
#   WATCHDOG_REQUIRED_SERVICES space-separated, default matches override
#   COMPOSE_PROJECT_DIR        default /home/anthonyturgman/openproject
#                             (set to the host project root by
#                              docker-compose.watchdog.yml; the container's
#                              working_dir is the same path)
#   COMPOSE_FILE               default "$COMPOSE_PROJECT_DIR/docker-compose.yml:$COMPOSE_PROJECT_DIR/docker-compose.override.yml"

set -u

INTERVAL="${WATCHDOG_INTERVAL_SECONDS:-300}"
REQUIRED="${WATCHDOG_REQUIRED_SERVICES:-db cache proxy web worker cron relay hocuspocus}"
WORK_DIR="${COMPOSE_PROJECT_DIR:-/home/anthonyturgman/openproject}"
COMPOSE_FLAGS="-f ${WORK_DIR}/docker-compose.yml -f ${WORK_DIR}/docker-compose.override.yml"
LOG_TAG="openproject-watchdog"

# Pause marker. scripts/upgrade.sh creates this file for the duration of an
# upgrade. While it exists the watchdog observes but does NOT recover, because
# an upgrade deliberately brings the stack down and rebuilds it, and the
# watchdog's `compose up -d` would race that sequence and start the previous
# image. The project tree is mounted read-only into the watchdog, so the
# marker can only be read, never written — the upgrade script owns it.
PAUSE_FILE="${WORK_DIR}/state/.upgrade-in-progress"

# The pause marker carries the epoch second it was created. If an upgrade is
# SIGKILLed the marker is never removed, and the watchdog would then refuse to
# recover the stack FOREVER — the exact outage it exists to prevent. A marker
# older than PAUSE_MAX_AGE_SECONDS is therefore treated as stale and ignored.
PAUSE_MAX_AGE_SECONDS="${WATCHDOG_PAUSE_MAX_AGE_SECONDS:-3600}"

pause_is_active() {
  [ -f "$PAUSE_FILE" ] || return 1
  local started now age
  started="$(cat "$PAUSE_FILE" 2>/dev/null | sed -n 's/^started_epoch=\([0-9]*\).*/\1/p')"
  if [ -z "$started" ]; then
    # Unparseable marker: treat it as active but say so, so a stale marker is
    # visible in the logs rather than silently ignored.
    log "pause marker present but unreadable — skipping recovery"
    return 0
  fi
  now="$(date -u +%s)"
  age=$(( now - started ))
  if [ "$age" -gt "$PAUSE_MAX_AGE_SECONDS" ]; then
    log "pause marker is stale (${age}s > ${PAUSE_MAX_AGE_SECONDS}s) — resuming recovery"
    return 1
  fi
  log "upgrade in progress (${PAUSE_FILE} present, ${age}s old) — skipping recovery"
  return 0
}

log() {
  printf '[%s] [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$LOG_TAG" "$*" >&2
}

cleanup() {
  log "watchdog exiting (signal received)"
  exit 0
}
trap cleanup INT TERM

log "starting; interval=${INTERVAL}s required=${REQUIRED}"
log "work_dir=${WORK_DIR}"

# Convert space-separated list to count for "all services running" comparison.
required_count=$(printf '%s\n' $REQUIRED | wc -l | tr -d ' ')

missing_services() {
  # `docker compose ps --services --filter status=running` prints the names of
  # services that currently have a running container, one per line. Return
  # (via stdout) the space-separated list of REQUIRED services that are NOT
  # in the running set. Returns nothing (empty stdout) if all are running.
  running=$(cd "$WORK_DIR" && docker compose $COMPOSE_FLAGS ps --services --filter status=running 2>/dev/null) || running=""
  if [ -z "$running" ]; then
    echo "$REQUIRED"
    return
  fi
  for svc in $REQUIRED; do
    if ! printf '%s\n' "$running" | grep -Fxq "$svc"; then
      printf '%s ' "$svc"
    fi
  done
}

recover() {
  # Two-phase recovery:
  #
  # 1. For each missing service, try `docker compose start <svc>` first.
  #    `start` is the right tool for a service whose container exists but is
  #    `Exited` (e.g. after a `docker kill`). `up -d` on an Exited container
  #    is a no-op because Compose considers the container "present".
  # 2. Then run `docker compose up -d --remove-orphans` to catch services
  #    whose containers were never created (e.g. after `docker compose down`
  #    wiped the whole project) and to clean up any orphans.
  #
  # Doing both in either order is safe: `start` is idempotent on a running
  # container (no-op), and `up -d` after `start` is a no-op on a started one.
  local missing="$1"
  local rc=0
  for svc in $missing; do
    log "starting service: $svc"
    out=$(cd "$WORK_DIR" && docker compose $COMPOSE_FLAGS start "$svc" 2>&1)
    local sub_rc=$?
    if [ -n "$out" ]; then
      printf '%s\n' "$out" | while IFS= read -r line; do
        [ -n "$line" ] && log "compose(start): $line"
      done
    fi
    if [ "$sub_rc" -ne 0 ]; then
      log "compose start $svc rc=$sub_rc (will retry via up -d)"
      rc=1
    fi
  done

  log "running 'docker compose up -d --remove-orphans' to ensure full stack"
  out=$(cd "$WORK_DIR" && docker compose $COMPOSE_FLAGS up -d --remove-orphans 2>&1)
  local up_rc=$?
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | while IFS= read -r line; do
      [ -n "$line" ] && log "compose(up): $line"
    done
  fi
  if [ "$up_rc" -eq 0 ] && [ "$rc" -eq 0 ]; then
    log "recovery complete"
  else
    log "recovery partial (start_rc=$rc up_rc=$up_rc); will retry next cycle"
  fi
}

# main loop
while :; do
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  if pause_is_active; then
    :
  else
    missing=$(missing_services)
    if [ -z "$missing" ]; then
      log "all ${required_count} required services running"
    else
      # trim trailing space
      missing=$(printf '%s' "$missing" | sed 's/ $//')
      log "missing services: $missing"
      recover "$missing"
    fi
  fi
  # Sleep, but wake up promptly on signal so `docker stop` is responsive.
  # POSIX sh has no sleep-with-signal; use a polling loop of 1s.
  i=0
  while [ "$i" -lt "$INTERVAL" ]; do
    sleep 1
    i=$((i + 1))
  done
done
