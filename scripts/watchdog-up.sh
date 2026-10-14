#!/bin/sh
# OpenProject Watchdog — bring-up helper.
# Idempotent: safe to run multiple times. Brings up the watchdog as a
# separate compose project so it survives `docker compose down` of the
# main openproject project.
#
# Usage:
#   ./scripts/watchdog-up.sh
#
# To stop the watchdog itself (e.g. before maintenance):
#   docker compose -p openproject-watchdog -f docker-compose.watchdog.yml down
set -u

PROJECT_ROOT="$(cd "$(dirname "${0}")/.." && pwd)"
WATCHDOG_COMPOSE="${PROJECT_ROOT}/docker-compose.watchdog.yml"

if [ ! -f "${WATCHDOG_COMPOSE}" ]; then
  echo "ERROR: ${WATCHDOG_COMPOSE} not found" >&2
  exit 1
fi

cd "${PROJECT_ROOT}"

# Use the openproject-watchdog project name so this compose file is
# independent of the main openproject project.
docker compose -p openproject-watchdog -f "${WATCHDOG_COMPOSE}" up -d 2>&1

echo
echo "Watchdog status:"
docker ps -a --filter name=openproject-watchdog --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
echo
echo "Tail of watchdog logs (Ctrl-C to stop watching):"
docker logs --tail 20 -f openproject-watchdog
