#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Deploy widget configuration to project overview page
# Usage: ./deploy-project-widgets.sh <project_id> <layout_config> [client_facing|internal|standard]

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

PROJECT_ID=$1
LAYOUT_CONFIG=$2
DASHBOARD_TYPE=${3:-standard}

echo ">>> Deploying widgets to project ${PROJECT_ID} using layout '${LAYOUT_CONFIG}' (${DASHBOARD_TYPE})..."

# Load layout config
WIDGETS=$(jq ".widgets" /home/anthonyturgman/openproject/configs/${LAYOUT_CONFIG}.json)

# Load query mapping for this project
QUERY_MAP_FILE=/home/anthonyturgman/openproject/state/query-mapping.jsonl
QUERY_MAP="{}"
if [ -f "$QUERY_MAP_FILE" ]; then
  QUERY_MAP=$(jq --arg pid "${PROJECT_ID}" \
    'select(.project_id == ($pid | tonumber)) | {(.ref_id): .query_id}' \
    "$QUERY_MAP_FILE" | jq -s 'add // {}')
fi

# For each widget in layout, configure via API
for row in $(echo $WIDGETS | jq -c '.[]'); do
  WIDGET_ID=$(echo $row | jq -r '.id')
  WIDGET_TYPE=$(echo $row | jq -r '.type')

  echo "  Configuring widget: ${WIDGET_ID} (${WIDGET_TYPE})..."

  # If query widget, resolve query_id from mapping
  if [ "$WIDGET_TYPE" == "query_widget" ]; then
    QUERY_REF=$(echo $row | jq -r '.query_ref')
    QUERY_ID=$(echo $QUERY_MAP | jq -r --arg ref "$QUERY_REF" '.[$ref] // "null"')
    if [ "$QUERY_ID" != "null" ]; then
      row=$(echo $row | jq --arg qid "$QUERY_ID" '.query_id = ($qid | tonumber)')
    fi
  fi

  # POST widget configuration to project overview grid
  # OpenProject uses a grid widget system — POST to /api/v3/grids with project scope
  PAYLOAD=$(echo $row | jq '{
    widgets: [{
      identifier: .id,
      startRow: .startRow,
      endRow: .endRow,
      startColumn: .startColumn,
      endColumn: .endColumn,
      options: (.config // {})
    }]
  }')

  if [ "$DRY_RUN" = "false" ]; then
    op_curl -X POST \
      -H "Content-Type: application/json" \
      -d "$PAYLOAD" \
      "http://localhost:8080/api/v3/projects/${PROJECT_ID}/grids" > /dev/null
  else
    echo "DRY RUN: would POST widget ${WIDGET_ID} payload to ${OP_URL}/api/v3/projects/${PROJECT_ID}/grids"
  fi

  echo "    Done."
done

echo ">>> Widget deployment complete for project ${PROJECT_ID}."
