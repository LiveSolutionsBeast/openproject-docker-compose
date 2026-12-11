#!/bin/bash
# Live Solutions — re-apply the "LiveSolutions User" global role to staff
# accounts (@livesolutionsnow.com). Idempotent; safe to run at any time.
#
# Used after upgrades/restores by scripts/upgrade.sh and on demand:
#   ./scripts/provision-ls-global-role.sh

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

SCRIPT="scripts/provision-ls-global-role.rb"
WEB_CONTAINER="$(docker compose ps -q web 2>/dev/null || true)"

if [ -z "$WEB_CONTAINER" ]; then
  echo "ERROR: web container is not running; cannot provision global roles." >&2
  exit 1
fi

docker cp "$SCRIPT" "${WEB_CONTAINER}:/tmp/provision-ls-global-role.rb"

docker exec "$WEB_CONTAINER" bash -lc \
  'cd /app && RAILS_ENV=production bundle exec rails runner /tmp/provision-ls-global-role.rb'

docker exec "$WEB_CONTAINER" rm -f /tmp/provision-ls-global-role.rb
