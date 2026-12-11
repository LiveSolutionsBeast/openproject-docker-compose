#!/usr/bin/env bash
# Global Livesolutions stack health check — runs from the OpenProject host.
# Checks all Cloudflare Tunnel public endpoints plus local stack components.
# Returns 0 only if all monitored endpoints pass.

set -euo pipefail

PASS=0
FAIL=0

# Cloudflare Managed Challenge rejects the default curl User-Agent with
# HTTP 403 (cf-mitigated: challenge). Without a browser UA every public
# endpoint looks down, so this check could not tell "the stack is down"
# from "Cloudflare challenged us" -- it was blind in both directions.
# Fixed 2026-11-25 during the WSL kernel-panic stabilisation work.
UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36'

check_url() {
  local name="$1"
  local url="$2"
  local expected="${3:-200}"
  local code
  code=$(curl -sS -L --max-time 20 -A "$UA" -o /dev/null -w "%{http_code}" "$url" 2>/dev/null || echo "000")
  if [ "$code" = "$expected" ]; then
    echo "[PASS] $name ($url) -> HTTP $code"
    PASS=$((PASS + 1))
  else
    echo "[FAIL] $name ($url) -> HTTP $code (expected $expected)"
    FAIL=$((FAIL + 1))
  fi
}

# check_alive — the origin only has to ANSWER. Anything other than a
# connection failure or a gateway error proves the service behind the tunnel
# is alive and serving. Used for endpoints whose exact status code is an
# implementation detail (buzz-relay answers 404 on / because it only speaks
# WebSocket there).
check_alive() {
  local name="$1"
  local url="$2"
  local code
  code=$(curl -sS -L --max-time 20 -A "$UA" -o /dev/null -w "%{http_code}" "$url" 2>/dev/null || echo "000")
  case "$code" in
    000|502|503|504)
      echo "[FAIL] $name ($url) -> HTTP $code (origin unreachable)"
      FAIL=$((FAIL + 1))
      ;;
    *)
      echo "[PASS] $name ($url) -> HTTP $code (origin reachable)"
      PASS=$((PASS + 1))
      ;;
  esac
}

# Discord alerting on state transition only — never per failed probe, or a
# broken stack would post to Discord every 30 minutes forever.
STATE_FILE="/home/anthonyturgman/ai-stack/stack-supervisor/state/global-health.state"
SUPERVISOR_ENV="/home/anthonyturgman/ai-stack/stack-supervisor/.env"

if [ -r "$SUPERVISOR_ENV" ]; then
  set +u
  # shellcheck disable=SC1091
  . "$SUPERVISOR_ENV"
  set -u
fi

alert_discord() {
  local msg="$1"
  if [ -z "${DISCORD_TOKEN:-}" ] || [ -z "${DISCORD_ALERT_CHANNEL_ID:-}" ]; then
    echo "[WARN] Discord credentials unavailable — alert not delivered: $msg"
    return 0
  fi
  local flat esc
  flat=$(printf '%s' "$msg" | tr '\n' ' ' | cut -c1-1900)
  esc=$(printf '%s' "$flat" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
  curl -sS -m 15 -o /dev/null \
    -H "Authorization: Bot ${DISCORD_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "{\"content\":\"${esc}\"}" \
    "https://discord.com/api/v10/channels/${DISCORD_ALERT_CHANNEL_ID}/messages" \
    >/dev/null 2>&1 || echo "[WARN] Discord POST failed (non-fatal)"
  return 0
}

echo "=== Global Stack Health Check ==="
echo "Timestamp: $(date -Iseconds)"
echo

# Public Cloudflare Tunnel endpoints (status subdomain has no Access)
check_url "status endpoint"     "https://status.livesolutionsnow.com/healthz" "200"
check_url "status page"         "https://status.livesolutionsnow.com/"       "200"
check_url "OpenProject login"     "https://projects.livesolutionsnow.com/login" "200"
check_url "OpenProject root"      "https://projects.livesolutionsnow.com"       "200"
check_url "AI stack"              "https://ai.livesolutionsnow.com"             "200"
check_url "n8n"                   "https://n8n.livesolutionsnow.com"            "200"
check_url "flows"                 "https://flows.livesolutionsnow.com"          "200"
check_url "comfy"                 "https://comfy.livesolutionsnow.com"          "200"
check_url "leads"                 "https://leads.livesolutionsnow.com"          "200"
check_url "qbo"                   "https://qbo.livesolutionsnow.com"            "404"
check_url "qbo-internal"          "https://qbo-internal.livesolutionsnow.com"   "200"
check_url "design"                "https://design.livesolutionsnow.com"         "200"
check_url "webhooks"              "https://webhooks.livesolutionsnow.com"       "200"

# The Buzz relay only speaks WebSocket on /, so it answers 404 there. What
# matters is that it ANSWERS at all — a 502 means the origin is down, which
# is exactly the 2026-10-08 failure mode.
check_alive "chat relay"          "https://chat.livesolutionsnow.com/"

# NOTE: cad.livesolutionsnow.com is deliberately NOT checked here. It sits
# behind Cloudflare Access, so an unauthenticated request gets the login page
# (302 -> 200) and would always look healthy. The CAD origin is covered by
# the stack-supervisor aggregate below, which probes it from inside the
# tunnel network where Access does not apply.

echo
echo "=== Stack Supervisor Aggregate (status.livesolutionsnow.com/status.json) ==="
agg_json=$(curl -sS --max-time 20 -A "$UA" https://status.livesolutionsnow.com/status.json 2>/dev/null || echo "")
if [ -z "$agg_json" ]; then
  echo "[FAIL] stack-supervisor aggregate -> could not be fetched"
  FAIL=$((FAIL + 1))
else
  agg_out=$(printf '%s' "$agg_json" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception as e:
    print("[FAIL] aggregate is not valid JSON: %s" % e)
    sys.exit(1)
s = d.get("summary", {})
print("[INFO] overall=%s generated_at=%s" % (d.get("overall"), d.get("generated_at")))
print("[INFO] projects=%s/%s services_healthy=%s/%s routes_ok=%s/%s" % (
    s.get("projects_up"), s.get("projects_total"),
    s.get("services_healthy"), s.get("services_total"),
    s.get("routes_ok"), s.get("routes_total")))
for name, st in sorted(d.get("projects", {}).items()):
    print("[%s] project %s -> %s" % ("PASS" if st == "up" else "FAIL", name, st))
for name, r in sorted(d.get("routes", {}).items()):
    ok = r.get("state") == "ok"
    print("[%s] route %s -> %s (HTTP %s, expected %s)" % (
        "PASS" if ok else "FAIL", name, r.get("state"), r.get("code"), r.get("expected")))
sys.exit(0 if d.get("overall") == "ok" else 1)
' 2>&1) && agg_rc=0 || agg_rc=1
  echo "$agg_out"
  if [ "$agg_rc" -eq 0 ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
  fi
fi

echo
echo "=== Local Docker Health ==="
local_status=$(docker compose -f /home/anthonyturgman/openproject/docker-compose.yml -f /home/anthonyturgman/openproject/docker-compose.override.yml ps --format json 2>/dev/null || true)
if [ -n "$local_status" ]; then
  echo "$local_status" | python3 -c "
import sys, json
for line in sys.stdin:
    try:
        r = json.loads(line)
        svc = r.get('Service', r.get('Name','unknown'))
        health = r.get('Health', 'unknown')
        state = r.get('State', 'unknown')
        if health == 'healthy' or state == 'running':
            print(f'[PASS] {svc} -> {health}/{state}')
        else:
            print(f'[FAIL] {svc} -> {health}/{state}')
    except Exception:
        pass
" || echo "[WARN] Could not parse local compose health"
else
  echo "[WARN] Could not read local compose health"
fi

echo
echo "=== Summary ==="
echo "Passed: $PASS"
echo "Failed: $FAIL"

# State-transition alerting: only speak up when the overall state CHANGES, so
# a long outage produces one message instead of one every 30 minutes forever.
prev_state="unknown"
if [ -r "$STATE_FILE" ]; then
  prev_state=$(cat "$STATE_FILE" 2>/dev/null || echo unknown)
fi
if [ "$FAIL" -eq 0 ]; then
  cur_state="ok"
else
  cur_state="fail"
fi
if [ "$cur_state" != "$prev_state" ]; then
  mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || true
  printf '%s\n' "$cur_state" > "$STATE_FILE" 2>/dev/null || true
  # The very first run has no previous state; record it silently rather than
  # announcing a recovery from a state that never existed.
  if [ "$prev_state" = "unknown" ]; then
    echo "[INFO] initial state recorded: $cur_state"
  elif [ "$cur_state" = "fail" ]; then
    alert_discord "global-health-check FAILED: $FAIL of $((PASS + FAIL)) checks failed (previous state: $prev_state). Re-run: /home/anthonyturgman/openproject/scripts/global-health-check.sh — journal: journalctl -u global-health-check.service -n 60"
  else
    alert_discord "global-health-check RECOVERED: all $PASS checks passing again (previous state: $prev_state)."
  fi
fi

if [ "$FAIL" -eq 0 ]; then
  echo "RESULT: ALL OK"
  exit 0
else
  echo "RESULT: FAILURES DETECTED"
  exit 1
fi
