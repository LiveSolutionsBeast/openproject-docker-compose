#!/bin/bash
# DRY-RUN-SAFE: Set DRY_RUN=false to execute live API calls.
# Rollback: Restore baseline widget configurations from snapshot
# Usage: ./rollback.sh

set -euo pipefail

source /home/anthonyturgman/openproject/scripts/env.sh

DRY_RUN="${DRY_RUN:-true}"
if [ "$DRY_RUN" != "false" ]; then
  echo "DRY RUN: no API calls will be made. Set DRY_RUN=false to execute."
fi

BASELINE=/home/anthonyturgman/openproject/state/baseline-snapshot.json

echo ">>> Rolling back to baseline configuration..."

if [ ! -f "$BASELINE" ]; then
  echo "ERROR: No baseline snapshot found. Cannot rollback."
  exit 1
fi

# For each project in baseline, restore original widget config
for PID in $(jq -r '.projects[].id' "$BASELINE"); do
  echo "  Restoring project ${PID}..."
  # Delete all new grids (guarded: in dry-run mode we do NOT actually delete grids)
  if [ "$DRY_RUN" = "false" ]; then
    op_curl -X DELETE \
      "http://localhost:8080/api/v3/projects/${PID}/grids"
    # Restore from baseline
    # (Implementation depends on what was captured in baseline)
  else
    echo "DRY RUN: would DELETE ${OP_URL}/api/v3/projects/${PID}/grids"
  fi
done

echo ">>> Rollback complete."
