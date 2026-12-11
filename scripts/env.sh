#!/bin/bash
# Environment configuration for OpenProject Dashboard Revamp
# Load credentials from environment or an external secrets path.
# DO NOT hardcode credentials in this file.

set -euo pipefail

# -----------------------------------------------------------------------------
# Endpoint configuration
# -----------------------------------------------------------------------------
# Public access via https://projects.livesolutionsnow.com is blocked by
# Cloudflare Access SSO for unauthenticated API calls. Always use the internal
# WSL endpoint from these scripts.
#
# Because OPENPROJECT_HOST__NAME=projects.livesolutionsnow.com and
# OPENPROJECT_HTTPS=true, Rails validates the Host header and requires
# X-Forwarded-Proto: https. Calling http://localhost:8080 directly from the
# host without those headers returns a 301 redirect to HTTPS or a 400
# "Invalid host_name configuration" error.
#
# Therefore all live API calls are made from inside the web container via
# docker compose exec, which bypasses host/IP issues and lets us set the
# required headers.
export OP_PROJECT_ROOT="${OP_PROJECT_ROOT:-/home/anthonyturgman/openproject}"
export OP_HOST_NAME="${OP_HOST_NAME:-projects.livesolutionsnow.com}"
export OP_BASE_URL="${OP_BASE_URL:-http://localhost:8080}"
export OP_URL="${OP_URL:-${OP_BASE_URL}}"

# -----------------------------------------------------------------------------
# API token
# -----------------------------------------------------------------------------
# Prefer an external secrets directory to avoid accidental git commits.
# The user can also set OP_TOKEN directly in the environment.
OP_SECRETS_DIR="${OP_SECRETS_DIR:-${HOME}/.secrets/openproject}"
OP_TOKEN_FILE="${OP_TOKEN_FILE:-${OP_SECRETS_DIR}/op-token.txt}"

if [ -z "${OP_TOKEN:-}" ] && [ -f "$OP_TOKEN_FILE" ]; then
  OP_TOKEN=$(cat "$OP_TOKEN_FILE")
fi

if [ -z "${OP_TOKEN:-}" ]; then
  echo "ERROR: OP_TOKEN not set." >&2
  echo "Set OP_TOKEN in the environment, or write the token to ${OP_TOKEN_FILE}" >&2
  exit 1
fi

export OP_TOKEN

# -----------------------------------------------------------------------------
# Reusable curl helper
# -----------------------------------------------------------------------------
# Usage: op_curl [curl-options] <url>
# All calls include authorization, the required Host / X-Forwarded-Proto headers,
# and run inside the OpenProject web container so internal DNS/host issues are
# avoided.
op_curl() {
  local url="${!#}"
  local args=("${@:1:$#-1}")
  docker compose -f "${OP_PROJECT_ROOT}/docker-compose.yml" \
    -f "${OP_PROJECT_ROOT}/docker-compose.override.yml" \
    exec -T web curl -sS \
    -H "Authorization: Bearer ${OP_TOKEN}" \
    -H "Host: ${OP_HOST_NAME}" \
    -H "X-Forwarded-Proto: https" \
    "${args[@]}" "${url}"
}
export -f op_curl

echo "OpenProject internal URL: ${OP_URL}"
echo "Token source: ${OP_TOKEN:+environment or secrets file}"
echo "API calls will run inside container: openproject-web-1"
