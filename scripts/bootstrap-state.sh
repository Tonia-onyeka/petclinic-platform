#!/usr/bin/env bash
# bootstrap-state.sh — one-time provisioning of the Terraform remote state backend.
#
# Creates (idempotently):
#   - S3 bucket  petclinic-terraform-state-<account-id>  (versioning, SSE-S3, all public access blocked)
#   - DynamoDB   petclinic-terraform-locks               (partition key LockID, String)
#
# Spec: docs/technical-spec.md#terraform-state-backend
# Jira: PETPLAT-2
#
# Usage:
#   scripts/bootstrap-state.sh [--region <aws-region>]
#
# Default region: eu-central-1. Safe to run multiple times.

set -euo pipefail

DEFAULT_REGION="eu-central-1"
TABLE_NAME="petclinic-terraform-locks"

usage() {
  cat <<'EOF'
Usage: scripts/bootstrap-state.sh [--region <aws-region>]

  --region   AWS region for the state bucket and lock table (default: eu-central-1)
  -h, --help Show this help
EOF
}

REGION="${DEFAULT_REGION}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --region)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "error: --region requires a value" >&2
        exit 1
      fi
      REGION="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if ! command -v aws >/dev/null 2>&1; then
  echo "error: aws CLI not found in PATH" >&2
  exit 1
fi

log() { echo "[bootstrap-state] $*"; }

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
if [[ -z "${ACCOUNT_ID}" || "${ACCOUNT_ID}" == "None" ]]; then
  echo "error: could not determine AWS account ID; check credentials" >&2
  exit 1
fi

BUCKET_NAME="petclinic-terraform-state-${ACCOUNT_ID}"
log "account=${ACCOUNT_ID} region=${REGION}"
log "bucket=${BUCKET_NAME} table=${TABLE_NAME}"

# ---------------------------------------------------------------------------
# S3 state bucket
# ---------------------------------------------------------------------------
if aws s3api head-bucket --bucket "${BUCKET_NAME}" >/dev/null 2>&1; then
  log "S3 bucket already exists — re-applying settings"
else
  log "creating S3 bucket ${BUCKET_NAME}"
  if [[ "${REGION}" == "us-east-1" ]]; then
    # us-east-1 rejects an explicit LocationConstraint
    aws s3api create-bucket --bucket "${BUCKET_NAME}" --region "${REGION}" >/dev/null
  else
    aws s3api create-bucket --bucket "${BUCKET_NAME}" --region "${REGION}" \
      --create-bucket-configuration "LocationConstraint=${REGION}" >/dev/null
  fi
  aws s3api wait bucket-exists --bucket "${BUCKET_NAME}"
fi

log "enabling versioning"
aws s3api put-bucket-versioning --bucket "${BUCKET_NAME}" \
  --versioning-configuration Status=Enabled

log "enabling SSE-S3 (AES256) default encryption"
aws s3api put-bucket-encryption --bucket "${BUCKET_NAME}" \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

log "blocking all public access"
aws s3api put-public-access-block --bucket "${BUCKET_NAME}" \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

log "tagging bucket"
aws s3api put-bucket-tagging --bucket "${BUCKET_NAME}" \
  --tagging 'TagSet=[{Key=Project,Value=petclinic},{Key=Environment,Value=shared},{Key=ManagedBy,Value=bootstrap-script}]'

# ---------------------------------------------------------------------------
# DynamoDB lock table
# ---------------------------------------------------------------------------
if aws dynamodb describe-table --table-name "${TABLE_NAME}" --region "${REGION}" >/dev/null 2>&1; then
  log "DynamoDB table already exists — skipping creation"
else
  log "creating DynamoDB table ${TABLE_NAME}"
  aws dynamodb create-table --region "${REGION}" \
    --table-name "${TABLE_NAME}" \
    --attribute-definitions AttributeName=LockID,AttributeType=S \
    --key-schema AttributeName=LockID,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST \
    --tags Key=Project,Value=petclinic Key=Environment,Value=shared Key=ManagedBy,Value=bootstrap-script \
    >/dev/null
  aws dynamodb wait table-exists --region "${REGION}" --table-name "${TABLE_NAME}"
fi

# ---------------------------------------------------------------------------
# Next steps
# ---------------------------------------------------------------------------
log "done. Initialise each environment with the bucket name:"
echo "  terraform -chdir=terraform/environments/dev  init -backend-config=\"bucket=${BUCKET_NAME}\""
echo "  terraform -chdir=terraform/environments/prod init -backend-config=\"bucket=${BUCKET_NAME}\""
