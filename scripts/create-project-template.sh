#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Create the "LS Standard Project" template in OpenProject
# This template includes: standard work package types, saved queries, widget layouts,
# wiki structure, and module configuration.

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

echo ">>> Creating LS Standard Project Template..."

# Step 1: Create template project
TEMPLATE_PAYLOAD=$(cat <<'EOF'
{
  "name": "LS Standard Project Template",
  "identifier": "ls-standard-template",
  "description": "Master template for all Live Solutions engineering projects. Includes standard work package types, dashboard widgets, saved queries, wiki structure, and module configuration.",
  "is_template": true,
  "active_modules": [
    "work_package_tracking",
    "gantt",
    "wiki",
    "meetings",
    "time_and_costs",
    "documents",
    "budgets",
    "team_planner"
  ]
}
EOF
)

if [ "$DRY_RUN" = "false" ]; then
  op_curl -X POST \
    -H "Content-Type: application/json" \
    -d "$TEMPLATE_PAYLOAD" \
    "http://localhost:8080/api/v3/projects"
else
  echo "DRY RUN: would POST template project payload to ${OP_URL}/api/v3/projects"
fi

# Step 2: Create standard work package types (planned payload; API call guarded by DRY_RUN)
TYPES=(
  '{"name":"Phase","color":"#4078c0","is_default":false}'
  '{"name":"Task","color":"#5fb85f","is_default":true}'
  '{"name":"Milestone","color":"#e8b500","is_default":false}'
  '{"name":"Risk","color":"#e84040","is_default":false}'
  '{"name":"Change Request","color":"#e8770e","is_default":false}'
  '{"name":"Deliverable","color":"#8b5cf6","is_default":false}'
  '{"name":"Meeting","color":"#00b8a9","is_default":false}'
)

for TYPE in "${TYPES[@]}"; do
  if [ "$DRY_RUN" = "false" ]; then
    op_curl -X POST \
      -H "Content-Type: application/json" \
      -d "$TYPE" \
      "http://localhost:8080/api/v3/types"
  else
    echo "DRY RUN: would POST work package type payload to ${OP_URL}/api/v3/types: ${TYPE}"
  fi
done

# Step 3: Deploy saved queries to template
if [ "$DRY_RUN" = "false" ]; then
  bash /home/anthonyturgman/openproject/scripts/deploy-saved-queries.sh \
    "ls-standard-template"
else
  echo "DRY RUN: would invoke /home/anthonyturgman/openproject/scripts/deploy-saved-queries.sh ls-standard-template"
fi

# Step 4: Deploy standard widget layout to template
if [ "$DRY_RUN" = "false" ]; then
  bash /home/anthonyturgman/openproject/scripts/deploy-project-widgets.sh \
    "ls-standard-template" "standard-project-homepage" "standard"
else
  echo "DRY RUN: would invoke /home/anthonyturgman/openproject/scripts/deploy-project-widgets.sh ls-standard-template standard-project-homepage standard"
fi

# Step 5: Create standard wiki pages
WIKI_PAGES=(
  '{"title":"Project Overview","parent":"Project Wiki Home"}'
  '{"title":"Team Roster","parent":"Project Wiki Home"}'
  '{"title":"Communication Plan","parent":"Project Wiki Home"}'
  '{"title":"Client Access Guide","parent":"Project Wiki Home"}'
  '{"title":"SOW Reference","parent":"Project Wiki Home"}'
  '{"title":"Decision Log","parent":"Project Wiki Home"}'
  '{"title":"Lessons Learned","parent":"Project Wiki Home"}'
)

for PAGE in "${WIKI_PAGES[@]}"; do
  TITLE=$(echo $PAGE | jq -r '.title')
  if [ "$DRY_RUN" = "false" ]; then
    op_curl -X POST \
      -H "Content-Type: application/json" \
      -d "{\"title\": \"${TITLE}\"}" \
      "http://localhost:8080/api/v3/projects/ls-standard-template/wiki"
  else
    echo "DRY RUN: would POST wiki page '${TITLE}' to ${OP_URL}/api/v3/projects/ls-standard-template/wiki"
  fi
done

# Step 6: Create pre-populated risk work packages (planned payload; API call guarded by DRY_RUN)
RISKS=(
  'Client data/facility access delays'
  'Vendor/equipment lead time variability'
  'Scope creep from client-side stakeholders'
  'Team member availability conflicts across projects'
  'Client decision-making delays at milestone gates'
  'Unexpected site conditions (for construction/installation)'
)

for RISK in "${RISKS[@]}"; do
  if [ "$DRY_RUN" = "false" ]; then
    op_curl -X POST \
      -H "Content-Type: application/json" \
      -d "{
        \"subject\": \"${RISK}\",
        \"type\": \"Risk\",
        \"status\": \"Open\",
        \"priority\": \"Medium\"
      }" \
      "http://localhost:8080/api/v3/projects/ls-standard-template/work_packages"
  else
    echo "DRY RUN: would POST risk work package '${RISK}' to ${OP_URL}/api/v3/projects/ls-standard-template/work_packages"
  fi
done

echo ">>> LS Standard Project Template created."
