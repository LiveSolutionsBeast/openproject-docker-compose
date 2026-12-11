#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Configure the Portfolios module for executive-level cross-project dashboard
# This gives Anthony and Cassandra a strategic overview of all active projects.
#
# IMPORTANT: Projects listed in /home/anthonyturgman/openproject/state/portfolio-projects.jsonl
# must be marked as portfolio projects BEFORE invoking /api/v3/portfolios.
# In dry-run mode (DRY_RUN=true, the default), this script must NOT call the API.

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

PORTFOLIO_PROJECTS_FILE=/home/anthonyturgman/openproject/state/portfolio-projects.jsonl

echo ">>> Configuring Portfolios module..."

# Step 1: Ensure Portfolios module is enabled globally
if [ "$DRY_RUN" = "false" ]; then
  op_curl -X PATCH \
    -H "Content-Type: application/json" \
    -d '{"modules": {"portfolios": true}}' \
    "http://localhost:8080/api/v3/settings" > /dev/null
else
  echo "DRY RUN: would PATCH ${OP_URL}/api/v3/settings with {\"modules\": {\"portfolios\": true}}"
fi

# Step 2: Mark each project in portfolio-projects.jsonl as a portfolio project
# (must happen BEFORE creating the executive portfolio that aggregates them).
if [ -f "$PORTFOLIO_PROJECTS_FILE" ]; then
  while IFS= read -r PID; do
    [ -z "$PID" ] && continue
    if [ "$DRY_RUN" = "false" ]; then
      op_curl -X PATCH \
        -H "Content-Type: application/json" \
        -d '{"is_portfolio": true}' \
        "http://localhost:8080/api/v3/projects/${PID}" > /dev/null
      echo "  Marked project ${PID} as portfolio project."
    else
      echo "DRY RUN: would PATCH project ${PID} with {\"is_portfolio\": true}"
    fi
  done < "$PORTFOLIO_PROJECTS_FILE"
else
  echo "WARNING: ${PORTFOLIO_PROJECTS_FILE} not found; skipping per-project portfolio marking."
fi

# Step 3: Create the "LS Executive Portfolio"
PORTFOLIO_PAYLOAD=$(cat <<'EOF'
{
  "name": "LS Executive Portfolio — All Active Projects",
  "description": "Strategic-level overview of all Live Solutions active client engagements. Visible to executive stakeholders for portfolio health monitoring.",
  "include_all_projects": true,
  "project_filter": {
    "status": ["!Closed", "!Archived"]
  }
}
EOF
)

if [ "$DRY_RUN" = "false" ]; then
  op_curl -X POST \
    -H "Content-Type: application/json" \
    -d "$PORTFOLIO_PAYLOAD" \
    "http://localhost:8080/api/v3/portfolios"
else
  echo "DRY RUN: would POST to ${OP_URL}/api/v3/portfolios with LS Executive Portfolio payload"
fi

# Step 4: Configure portfolio dashboard widgets
PORTFOLIO_WIDGETS=$(cat <<'EOF'
{
  "widgets": [
    {
      "identifier": "portfolio_project_list",
      "startRow": 0,
      "endRow": 2,
      "startColumn": 0,
      "endColumn": 8,
      "options": {
        "columns": ["name", "status", "progress", "finish_date", "project_manager"],
        "group_by": "status"
      }
    },
    {
      "identifier": "portfolio_timeline",
      "startRow": 0,
      "endRow": 2,
      "startColumn": 8,
      "endColumn": 12,
      "options": {
        "zoom": "months"
      }
    },
    {
      "identifier": "portfolio_risk_summary",
      "startRow": 2,
      "endRow": 3,
      "startColumn": 0,
      "endColumn": 6,
      "options": {
        "query_filter": {"type_id": "Risk", "priority": ["High", "Immediate"]}
      }
    },
    {
      "identifier": "portfolio_budget_health",
      "startRow": 2,
      "endRow": 3,
      "startColumn": 6,
      "endColumn": 12,
      "options": {
        "show_budget_vs_actual": true,
        "show_burn_rate": true
      }
    }
  ]
}
EOF
)

# Apply widgets to portfolio
if [ "$DRY_RUN" = "false" ]; then
  op_curl -X POST \
    -H "Content-Type: application/json" \
    -d "$PORTFOLIO_WIDGETS" \
    "http://localhost:8080/api/v3/portfolios/1/grids"
else
  echo "DRY RUN: would POST portfolio widget grid to ${OP_URL}/api/v3/portfolios/1/grids"
fi

echo ">>> Portfolios configuration complete."
