#!/bin/bash
# OpenProject post-upgrade / periodic health checks.
# Verifies that data, formatting, style, and core integrations survive an upgrade.
#
# Usage:
#   ./scripts/health-check.sh

set -e
set -o pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

PUBLIC_URL="${OPENPROJECT_BASE_URL:-https://projects.livesolutionsnow.com}"
INTERNAL_PROXY="http://proxy:80"
# Cloudflare Managed Challenge answers 403 (cf-mitigated: challenge) to the
# default curl User-Agent. Without a browser UA every public endpoint looks
# down, which would trigger a false rollback during an upgrade.
UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36'
FAILED=0

log() {
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
}

warn() {
  log "WARN: $*" >&2
  FAILED=$((FAILED+1))
}

fail() {
  log "FAIL: $*" >&2
  FAILED=$((FAILED+1))
}

# Run a command inside the web container, retrying while the container is
# still settling. `docker compose exec` fails transiently while a container is
# being (re)created — which is exactly the window right after an upgrade. A
# transient failure here must not be reported as a broken customisation, or a
# successful upgrade would be rolled back for no reason.
#
# Usage: web_exec <description> <command...>
web_exec() {
  local desc="$1"; shift
  local attempt
  for attempt in $(seq 1 10); do
    if docker compose exec -T web "$@" > /dev/null 2>&1; then
      return 0
    fi
    if [ "$attempt" -eq 10 ]; then
      log "FAIL: ${desc} (failed after ${attempt} attempts)" >&2
      FAILED=$((FAILED+1))
      return 1
    fi
    sleep 3
  done
  return 1
}

# Wait until the web container is up and able to run a command. Returns
# non-zero (without counting a failure) if it never becomes ready.
wait_for_web() {
  local attempt
  for attempt in $(seq 1 30); do
    if docker compose exec -T web true > /dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

# ---------------------------------------------------------------------------
# 1. Container health
# ---------------------------------------------------------------------------
log "Checking required containers are running/healthy..."
required_services=(db web worker cron proxy relay hocuspocus)
for svc in "${required_services[@]}"; do
  container="$(docker compose ps -q "${svc}" 2>/dev/null || true)"
  if [ -z "$container" ]; then
    fail "Service ${svc} has no running container"
  else
    log "OK: ${svc} is running"
  fi
done

# ---------------------------------------------------------------------------
# 2. Database connectivity and basic integrity
# ---------------------------------------------------------------------------
log "Checking database connectivity..."
if docker compose exec -T db pg_isready -U postgres -d openproject > /dev/null 2>&1; then
  log "OK: PostgreSQL is ready"
else
  fail "PostgreSQL is not ready"
fi

log "Checking database row counts..."
user_count="$(docker compose exec -T db psql -U postgres -d openproject -At -c 'SELECT COUNT(*) FROM users;' 2>/dev/null || echo -1)"
if [ "$user_count" -ge 0 ] 2>/dev/null; then
  log "OK: users table readable (count=${user_count})"
else
  fail "Could not read users table"
fi

# ---------------------------------------------------------------------------
# 3. Web health endpoint
# ---------------------------------------------------------------------------
# Settle first: right after a restart the web container may still be
# (re)creating, and every `docker compose exec` against it fails until it is.
log "Waiting for the web container to settle..."
if wait_for_web; then
  log "OK: web container is accepting commands"
else
  log "FAIL: web container did not become ready in time" >&2
  FAILED=$((FAILED+1))
fi

log "Checking OpenProject health endpoint..."
for i in $(seq 1 30); do
  if docker compose exec -T web curl -fsS -H 'Host: projects.livesolutionsnow.com' -H 'X-Forwarded-Proto: https' http://localhost:8080/health_checks/default > /dev/null 2>&1; then
    log "OK: OpenProject health endpoint returns success"
    break
  fi
  if [ "$i" -eq 30 ]; then
    fail "OpenProject health endpoint failed after 30 attempts"
  fi
  sleep 2
done

# ---------------------------------------------------------------------------
# 4. Brand theme CSS is reachable
# ---------------------------------------------------------------------------
log "Checking brand theme CSS is served..."
for i in $(seq 1 30); do
  if docker compose exec -T web curl -fsS -H 'Host: projects.livesolutionsnow.com' -H 'X-Forwarded-Proto: https' "http://localhost:8080/stylesheets/livesolutions-theme.css" > /dev/null 2>&1; then
    log "OK: livesolutions-theme.css is reachable"
    break
  fi
  if [ "$i" -eq 30 ]; then
    fail "livesolutions-theme.css is not reachable (brand formatting may be broken)"
  fi
  sleep 2
done

# ---------------------------------------------------------------------------
# 5. Custom plugin path mounted
# ---------------------------------------------------------------------------
log "Checking custom plugin mount..."
if web_exec "openproject-livesolutions plugin directory missing" \
     test -d /app/plugins/openproject-livesolutions; then
  log "OK: openproject-livesolutions plugin directory mounted"
fi

# ---------------------------------------------------------------------------
# 6. Cloudflare Access initializer present
# ---------------------------------------------------------------------------
log "Checking Cloudflare Access initializer..."
if web_exec "cloudflare_access_auth.rb initializer missing (SSO will break)" \
     test -f /app/config/initializers/custom/cloudflare_access_auth.rb; then
  log "OK: cloudflare_access_auth.rb initializer present"
fi

# ---------------------------------------------------------------------------
# 7. Premium feature unlock initializer mounted
# ---------------------------------------------------------------------------
log "Checking premium feature unlock initializer..."
if web_exec "community_unlock.rb initializer missing; premium features will re-lock" \
     test -f /app/config/initializers/custom/community_unlock.rb; then
  log "OK: community_unlock.rb initializer present (premium features remain unlocked)"
fi

# ---------------------------------------------------------------------------
# 7. Public site returns 200 and contains login form
# ---------------------------------------------------------------------------
log "Checking public login page via Cloudflare Tunnel..."
if curl -fsS -L --max-time 30 -A "$UA" "${PUBLIC_URL}/login" > /dev/null 2>&1; then
  log "OK: public URL ${PUBLIC_URL}/login reachable"
else
  warn "Public URL ${PUBLIC_URL}/login not reachable (may be expected from this host)"
fi

# ---------------------------------------------------------------------------
# 7a. Hierarchy collapse state migration applied
# ---------------------------------------------------------------------------
log "Checking hierarchy collapse state migration..."
if web_exec "user_hierarchy_collapse_states table missing (migration not applied)" \
     /app/bin/rails runner "exit(UserHierarchyCollapseState.table_exists? ? 0 : 1)"; then
  log "OK: user_hierarchy_collapse_states table exists"
fi

# ---------------------------------------------------------------------------
# 7b. Pagination default patch active (API default pageSize is 100)
# ---------------------------------------------------------------------------
log "Checking pagination default patch..."
if web_exec "API default pageSize is not 100 (pagination patch not active)" \
     /app/bin/rails runner "
  q = Query.new_default
  h = API::V3::Queries::QueryParamsRepresenter.new(q).to_h
  exit(h[:pageSize] == 100 ? 0 : 1)
"; then
  log "OK: API default pageSize is 100"
fi



# ---------------------------------------------------------------------------
# 7d. Live Solutions user provisioning initializer present
# ---------------------------------------------------------------------------
log "Checking Live Solutions user provisioning initializer..."
if web_exec "ls_user_provisioning.rb initializer missing (new staff accounts get no global role)" \
     test -f /app/config/initializers/custom/ls_user_provisioning.rb; then
  log "OK: ls_user_provisioning.rb initializer present"
fi

# ---------------------------------------------------------------------------
# 7e. 'LiveSolutions User' global role exists with expected permissions
# ---------------------------------------------------------------------------
log "Checking 'LiveSolutions User' global role..."
role_perm_count="$(docker compose exec -T db psql -U postgres -d openproject -At -c "
  SELECT COUNT(*) FROM roles r
  JOIN role_permissions rp ON rp.role_id = r.id
  WHERE r.name = 'LiveSolutions User'
    AND r.type = 'GlobalRole'
    AND rp.permission IN ('add_project','view_all_principals','view_user_email');
" 2>/dev/null | tr -d '[:space:]' || echo -1)"

if [ "$role_perm_count" = "3" ]; then
  log "OK: 'LiveSolutions User' global role carries all 3 permissions"
else
  fail "'LiveSolutions User' global role missing or incomplete (count=${role_perm_count}); run ./scripts/provision-ls-global-role.sh"
fi

# ---------------------------------------------------------------------------
# 7f. Staff accounts hold the global role
# ---------------------------------------------------------------------------
log "Checking staff accounts hold the global role..."
missing_count="$(docker compose exec -T db psql -U postgres -d openproject -At -c "
  SELECT COUNT(*) FROM users u
  WHERE lower(u.mail) LIKE '%@livesolutionsnow.com'
    AND u.admin IS FALSE
    AND u.status <> 3
    AND NOT EXISTS (
      SELECT 1 FROM members m
      JOIN member_roles mr ON mr.member_id = m.id
      WHERE m.user_id = u.id
        AND m.project_id IS NULL
        AND mr.role_id = (SELECT id FROM roles WHERE name = 'LiveSolutions User')
    );
" 2>/dev/null | tr -d '[:space:]' || echo -1)"

if [ "$missing_count" = "0" ]; then
  log "OK: every staff account holds the 'LiveSolutions User' global role"
else
  fail "${missing_count} staff account(s) missing the global role; run ./scripts/provision-ls-global-role.sh"
fi

# ---------------------------------------------------------------------------
# 8. Asset directory writable and not empty (after real use)
# ---------------------------------------------------------------------------
log "Checking asset directory..."
asset_size="$(docker compose exec -T web du -sb /var/openproject/assets 2>/dev/null | cut -f1 || echo -1)"
if [ "$asset_size" -ge 0 ] 2>/dev/null; then
  log "OK: asset directory accessible (size=${asset_size} bytes)"
else
  warn "Could not determine asset directory size"
fi

# ---------------------------------------------------------------------------
# 7c. Global status endpoint (status.livesolutionsnow.com/healthz)
# ---------------------------------------------------------------------------
log "Checking global status endpoint..."
if curl -fsS -L --max-time 30 -A "$UA" "https://status.livesolutionsnow.com/healthz" 2>/dev/null | grep -q "OK"; then
  log "OK: https://status.livesolutionsnow.com/healthz returns OK"
else
  warn "Global status endpoint did not return OK"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if [ "$FAILED" -eq 0 ]; then
  log "HEALTH CHECK PASSED"
  exit 0
else
  log "HEALTH CHECK FAILED: ${FAILED} issue(s) detected"
  exit 1
fi
