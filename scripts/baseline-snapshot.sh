#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Baseline snapshot: capture current state of all projects before revamp
# Usage: ./baseline-snapshot.sh

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
  echo "DRY RUN: would enumerate projects via ${OP_URL}/api/v3/projects?pageSize=200"
  echo "DRY RUN: would capture grids, queries, and memberships for each project"
  echo "DRY RUN: would write baseline snapshot to /home/anthonyturgman/openproject/state/baseline-snapshot.json"
  exit 0
fi

BASELINE=/home/anthonyturgman/openproject/state/baseline-snapshot.json

echo ">>> Capturing baseline snapshot..."

# Get all projects
PROJECTS_JSON=$(op_curl "http://localhost:8080/api/v3/projects?pageSize=200")

# Start building baseline
echo "{" > $BASELINE
echo "  \"timestamp\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"," >> $BASELINE
echo "  \"projects\": [" >> $BASELINE

PROJECT_IDS=$(echo $PROJECTS_JSON | jq -r '._embedded.elements[].id')
FIRST=true

for PID in $PROJECT_IDS; do
  if [ "$FIRST" = true ]; then
    FIRST=false
  else
    echo "," >> $BASELINE
  fi

  # Get project details
  PROJECT=$(op_curl "http://localhost:8080/api/v3/projects/${PID}")

  # Get current grids/widgets
  GRIDS=$(op_curl "http://localhost:8080/api/v3/projects/${PID}/grids" || echo '{"_embedded":{"elements":[]}}')

  # Get current queries
  QUERIES=$(op_curl "http://localhost:8080/api/v3/projects/${PID}/queries" || echo '{"_embedded":{"elements":[]}}')

  # Get memberships
  MEMBERS=$(op_curl "http://localhost:8080/api/v3/projects/${PID}/memberships?pageSize=200" || echo '{"_embedded":{"elements":[]}}')

  # Write project baseline
  echo -n "    {\"id\": ${PID}, \"name\": \"$(echo $PROJECT | jq -r '.name')\", \"grids\": $(echo $GRIDS | jq '._embedded.elements'), \"queries\": $(echo $QUERIES | jq '._embedded.elements'), \"memberships\": $(echo $MEMBERS | jq '._embedded.elements | length')}" >> $BASELINE
done

echo "" >> $BASELINE
echo "  ]" >> $BASELINE
echo "}" >> $BASELINE

echo ">>> Baseline snapshot saved to $BASELINE"
