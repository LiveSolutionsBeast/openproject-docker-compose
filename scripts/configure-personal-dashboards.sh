#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Configure personal "My Page" dashboards for key Live Solutions roles

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

echo ">>> Configuring personal dashboards..."

# Define role-based personal dashboard templates
declare -A PERSONAL_DASHBOARDS

# PM Dashboard (Cassandra, EPMs)
PERSONAL_DASHBOARDS["pm"]='{
  "widgets": [
    {"identifier": "assigned_tasks", "startRow": 0, "endRow": 1, "startColumn": 0, "endColumn": 8},
    {"identifier": "watched_items", "startRow": 0, "endRow": 1, "startColumn": 8, "endColumn": 12},
    {"identifier": "upcoming_meetings", "startRow": 1, "endRow": 2, "startColumn": 0, "endColumn": 6},
    {"identifier": "time_tracking_weekly", "startRow": 1, "endRow": 2, "startColumn": 6, "endColumn": 12},
    {"identifier": "my_open_risks", "startRow": 2, "endRow": 3, "startColumn": 0, "endColumn": 12}
  ]
}'

# Engineer Dashboard (Sean, Adam, contractors)
PERSONAL_DASHBOARDS["engineer"]='{
  "widgets": [
    {"identifier": "assigned_tasks", "startRow": 0, "endRow": 2, "startColumn": 0, "endColumn": 8},
    {"identifier": "time_tracking_weekly", "startRow": 0, "endRow": 1, "startColumn": 8, "endColumn": 12},
    {"identifier": "upcoming_meetings", "startRow": 1, "endRow": 2, "startColumn": 8, "endColumn": 12},
    {"identifier": "recent_activity", "startRow": 2, "endRow": 3, "startColumn": 0, "endColumn": 12}
  ]
}'

# Executive Dashboard (Anthony, Cassandra)
PERSONAL_DASHBOARDS["executive"]='{
  "widgets": [
    {"identifier": "portfolio_overview", "startRow": 0, "endRow": 2, "startColumn": 0, "endColumn": 12},
    {"identifier": "high_priority_items", "startRow": 2, "endRow": 3, "startColumn": 0, "endColumn": 6},
    {"identifier": "portfolio_budget_health", "startRow": 2, "endRow": 3, "startColumn": 6, "endColumn": 12}
  ]
}'

# Map users to roles
declare -A USER_ROLES
USER_ROLES["anthony@livesolutionsnow.com"]="executive"
USER_ROLES["cassandra@livesolutionsnow.com"]="executive"
USER_ROLES["cturgman@gmail.com"]="executive"
USER_ROLES["anthony.turgman@twelve.co"]="pm"
USER_ROLES["cassandra.turgman@twelve.co"]="pm"
USER_ROLES["adam@sepiontechnologies.com"]="engineer"

# Apply personal dashboards
for EMAIL in "${!USER_ROLES[@]}"; do
  ROLE="${USER_ROLES[$EMAIL]}"
  WIDGETS="${PERSONAL_DASHBOARDS[$ROLE]}"

  echo "  Configuring ${ROLE} dashboard for ${EMAIL}..."

  # Get user ID
  if [ "$DRY_RUN" = "false" ]; then
    USER_ID=$(op_curl \
      "http://localhost:8080/api/v3/users?filters=[{\"name\":{\"operator\":\"~\",\"value\":\"${EMAIL}\"}}]" | \
      jq -r '._embedded.elements[0].id')
  else
    echo "DRY RUN: would GET ${OP_URL}/api/v3/users?filters=...email=${EMAIL}"
    USER_ID="<dry-run>"
  fi

  if [ "$USER_ID" == "null" ]; then
    echo "    SKIP: User not found"
    continue
  fi

  # Apply personal dashboard (My Page) widgets
  if [ "$DRY_RUN" = "false" ]; then
    op_curl -X PUT \
      -H "Content-Type: application/json" \
      -d "{\"widgets\": $WIDGETS}" \
      "http://localhost:8080/api/v3/users/${USER_ID}/my_page_grid" > /dev/null
  else
    echo "DRY RUN: would PUT personal dashboard widgets for user ${USER_ID} (${EMAIL}, ${ROLE})"
  fi

  echo "    Done."
done

echo ">>> Personal dashboard configuration complete."
