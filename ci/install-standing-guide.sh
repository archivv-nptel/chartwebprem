#!/usr/bin/env bash
set -euo pipefail

REPO="${1:-archivv-nptel/chartwebprem}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Publishing standing engineering guide issue to ${REPO}..."
gh issue create \
  --repo "${REPO}" \
  --title "Standing Engineering & Verification Guide (4-Layer Production Gate)" \
  --body-file "${SCRIPT_DIR}/standing-guide-issue.md"
