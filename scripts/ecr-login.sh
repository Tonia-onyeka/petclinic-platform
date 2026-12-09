#!/usr/bin/env bash
# ecr-login.sh — authenticate Docker to the ECR private registry.
#
# Spec: docs/technical-spec.md#ecr-container-registry
# Jira: PETPLAT-21
#
# Usage:
#   scripts/ecr-login.sh [--region <aws-region>]
#
# Default region: eu-central-1. Uses the ambient AWS credentials
# (e.g. AWS_PROFILE=petclinic-bootstrap). Works on macOS and Linux.

set -euo pipefail

DEFAULT_REGION="eu-central-1"

usage() {
  cat <<'EOF'
Usage: scripts/ecr-login.sh [--region <aws-region>]

  --region   AWS region of the ECR registry (default: eu-central-1)
  -h, --help Show this help
EOF
}

REGION="${DEFAULT_REGION}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --region)
      [[ $# -ge 2 && -n "$2" ]] || { echo "error: --region needs a value" >&2; exit 2; }
      REGION="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

for cmd in aws docker; do
  command -v "${cmd}" >/dev/null 2>&1 || { echo "error: ${cmd} not found in PATH" >&2; exit 1; }
done

ACCOUNT_ID="$(aws sts get-caller-identity --region "${REGION}" --query Account --output text)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

aws ecr get-login-password --region "${REGION}" \
  | docker login --username AWS --password-stdin "${REGISTRY}"

echo "Logged in to ${REGISTRY}"
