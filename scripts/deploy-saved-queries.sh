#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Deploy standard saved queries to all active projects in OpenProject
# Usage: ./deploy-saved-queries.sh [project_id]  (if no project_id, deploys to ALL projects)

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

QUERIES_FILE=/home/anthonyturgman/openproject/configs/saved-query-library.json

# Get project list
if [ -n "${1:-}" ]; then
  PROJECT_IDS=("$1")
else
  if [ "$DRY_RUN" = "false" ]; then
    PROJECT_IDS=$(op_curl "http://localhost:8080/api/v3/projects?pageSize=200" | \
      jq -r '._embedded.elements[].id')
  else
    echo "DRY RUN: would fetch project list via ${OP_URL}/api/v3/projects?pageSize=200"
    PROJECT_IDS=""
  fi
fi

for PROJECT_ID in $PROJECT_IDS; do
  echo ">>> Deploying queries to project ${PROJECT_ID}..."

  # Parse each query from library and create via API
  for row in $(jq -c '.queries[]' "$QUERIES_FILE"); do
    REF_ID=$(echo $row | jq -r '.ref_id')
    NAME=$(echo $row | jq -r '.name')

    # Build query payload
    PAYLOAD=$(echo $row | jq '{
      name: .name,
      filters: .filters,
      sortBy: .sort_by,
      groupBy: .group_by,
      displayRepresentation: {
        columns: .display_columns
      }
    }')

    # Create query
    if [ "$DRY_RUN" = "false" ]; then
      RESPONSE=$(op_curl -X POST \
        -H "Content-Type: application/json" \
        -d "$PAYLOAD" \
        "http://localhost:8080/api/v3/projects/${PROJECT_ID}/queries")

      QUERY_ID=$(echo $RESPONSE | jq -r '.id')
      echo "  Created query '${NAME}' (ref: ${REF_ID}) -> ID: ${QUERY_ID}"
    else
      echo "DRY RUN: would POST query '${NAME}' (ref: ${REF_ID}) to ${OP_URL}/api/v3/projects/${PROJECT_ID}/queries"
      QUERY_ID="<dry-run>"
    fi

    # Save mapping for widget deployment
    echo "{\"project_id\": ${PROJECT_ID}, \"ref_id\": \"${REF_ID}\", \"query_id\": ${QUERY_ID}}" >> \
      /home/anthonyturgman/openproject/state/query-mapping.jsonl
  done
done

echo ">>> Saved query deployment complete."
