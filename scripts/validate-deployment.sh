#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Validate that all widgets, queries, and dashboards were deployed correctly

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

echo ">>> Validating dashboard deployment..."

VALIDATION_REPORT=/home/anthonyturgman/openproject/state/validation-report.json

if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: would check widgets/queries for every project via ${OP_URL}/api/v3/projects?pageSize=200"
  echo "DRY RUN: would check portfolio configuration at ${OP_URL}/api/v3/portfolios"
  echo "DRY RUN: would check template existence at ${OP_URL}/api/v3/projects/ls-standard-template"
  echo "DRY RUN: would write validation report to ${VALIDATION_REPORT}"
  exit 0
fi

echo "{" > $VALIDATION_REPORT
echo "  \"timestamp\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"," >> $VALIDATION_REPORT

# Check 1: All projects have widgets configured
echo "  \"projects\": [" >> $VALIDATION_REPORT
PROJECT_IDS=$(op_curl "http://localhost:8080/api/v3/projects?pageSize=200" | \
  jq -r '._embedded.elements[].id')

FIRST=true
for PID in $PROJECT_IDS; do
  # Check for grids (widgets)
  WIDGET_COUNT=$(op_curl "http://localhost:8080/api/v3/projects/${PID}/grids" | \
    jq '._embedded.elements | length' || echo 0)

  # Check for saved queries
  QUERY_COUNT=$(op_curl "http://localhost:8080/api/v3/projects/${PID}/queries" | \
    jq '._embedded.elements | length' || echo 0)

  if [ "$FIRST" = true ]; then
    FIRST=false
  else
    echo "," >> $VALIDATION_REPORT
  fi
  echo "    {\"project_id\": ${PID}, \"widgets\": ${WIDGET_COUNT}, \"queries\": ${QUERY_COUNT}}" >> $VALIDATION_REPORT
done
echo "  ]," >> $VALIDATION_REPORT

# Check 2: Portfolio configured
PORTFOLIO_EXISTS=$(op_curl "http://localhost:8080/api/v3/portfolios" | jq '._embedded.elements | length' || echo 0)
echo "  \"portfolios_configured\": ${PORTFOLIO_EXISTS}," >> $VALIDATION_REPORT

# Check 3: Template created
TEMPLATE_EXISTS=$(op_curl "http://localhost:8080/api/v3/projects/ls-standard-template" | jq -r '.id != null' || echo false)
echo "  \"template_created\": ${TEMPLATE_EXISTS}" >> $VALIDATION_REPORT

echo "}" >> $VALIDATION_REPORT

echo ">>> Validation complete. Report: $VALIDATION_REPORT"
echo ""
cat $VALIDATION_REPORT | jq .
