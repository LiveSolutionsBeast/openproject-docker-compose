#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Master script: Full dashboard revamp across all projects
# Executes the complete sequence: audit → deploy queries → deploy widgets → configure portfolios → validate
# Usage: bash revamp-all-projects.sh

set -euo pipefail

echo "=========================================="
echo " OpenProject Dashboard Revamp — Master"
echo "=========================================="

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

SCRIPTS_DIR=/home/anthonyturgman/openproject/scripts
STATE_DIR=/home/anthonyturgman/openproject/state

mkdir -p "$STATE_DIR"

# Step 1: Baseline snapshot
echo ""
echo "[STEP 1/6] Capturing baseline snapshot of all projects..."
if [ "$DRY_RUN" = "false" ]; then
  bash "${SCRIPTS_DIR}/baseline-snapshot.sh"
else
  echo "DRY RUN: would invoke ${SCRIPTS_DIR}/baseline-snapshot.sh"
fi

# Step 2: Deploy saved queries to all projects
echo ""
echo "[STEP 2/6] Deploying saved query library to all active projects..."
if [ "$DRY_RUN" = "false" ]; then
  rm -f "${STATE_DIR}/query-mapping.jsonl"
  bash "${SCRIPTS_DIR}/deploy-saved-queries.sh"
else
  echo "DRY RUN: would remove ${STATE_DIR}/query-mapping.jsonl and invoke ${SCRIPTS_DIR}/deploy-saved-queries.sh"
fi

# Step 3: Deploy standard widget layouts to all projects
echo ""
echo "[STEP 3/6] Deploying standard project homepage widgets..."
if [ "$DRY_RUN" = "false" ]; then
  PROJECT_IDS=$(op_curl "http://localhost:8080/api/v3/projects?pageSize=200" | \
    jq -r '._embedded.elements[].id')

  for PID in $PROJECT_IDS; do
    # Determine if project has client members (client-facing vs internal)
    HAS_CLIENTS=$(op_curl "http://localhost:8080/api/v3/projects/${PID}/memberships?pageSize=200" | \
      jq '[._embedded.elements[] | select(._links.principal.title | test("Client"; "i"))] | length' || echo 0)

    if [ "$HAS_CLIENTS" -gt 0 ]; then
      echo "  Project ${PID}: Client-facing → deploying client dashboard"
      bash "${SCRIPTS_DIR}/deploy-project-widgets.sh" \
        $PID "client-facing-dashboard" "client_facing"
    else
      echo "  Project ${PID}: Internal → deploying internal dashboard"
      bash "${SCRIPTS_DIR}/deploy-project-widgets.sh" \
        $PID "internal-project-dashboard" "internal"
    fi
  done
else
  echo "DRY RUN: would fetch project list from ${OP_URL}/api/v3/projects?pageSize=200"
  echo "DRY RUN: for each project, would inspect memberships to choose client-facing vs internal layout"
  echo "DRY RUN: would invoke ${SCRIPTS_DIR}/deploy-project-widgets.sh per project"
fi

# Step 4: Configure Portfolios module
echo ""
echo "[STEP 4/6] Configuring executive portfolio dashboard..."
if [ "$DRY_RUN" = "false" ]; then
  bash "${SCRIPTS_DIR}/configure-portfolios.sh"
else
  echo "DRY RUN: would invoke ${SCRIPTS_DIR}/configure-portfolios.sh"
fi

# Step 5: Configure personal dashboards (My Page) for key users
echo ""
echo "[STEP 5/6] Configuring personal dashboards for key users..."
if [ "$DRY_RUN" = "false" ]; then
  bash "${SCRIPTS_DIR}/configure-personal-dashboards.sh"
else
  echo "DRY RUN: would invoke ${SCRIPTS_DIR}/configure-personal-dashboards.sh"
fi

# Step 6: Validation
echo ""
echo "[STEP 6/6] Validating deployment..."
if [ "$DRY_RUN" = "false" ]; then
  bash "${SCRIPTS_DIR}/validate-deployment.sh"
else
  echo "DRY RUN: would invoke ${SCRIPTS_DIR}/validate-deployment.sh"
fi

echo ""
echo "=========================================="
echo " OpenProject Dashboard Revamp — COMPLETE"
echo "=========================================="
echo ""
echo "Baseline:    state/baseline-snapshot.json"
echo "Queries:     state/query-mapping.jsonl"
echo "Validation:  state/validation-report.json"
echo ""
echo "Next step: Update PM Playbook (Note ID: 619ce244-deab-4f7e-930e-c04a15f2b3e2)"
echo "           with new dashboard configuration documentation per Phase 7.2"
