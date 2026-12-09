#!/usr/bin/env bash
# install-eso.sh — install or upgrade External Secrets Operator on a petclinic EKS cluster.
#
# Installs the CRDs and controllers only. The service account, ClusterSecretStore and
# ExternalSecrets are applied afterwards from k8s/overlays/{env}/external-secrets
# (docs/secrets-management.md). The script never changes the current kubectl context.
#
# Spec: docs/technical-spec.md#external-secrets-operator-eso
# Jira: PETPLAT-34. Decisions: ADR-0017.
#
# Usage:
#   scripts/install-eso.sh [--env dev|prod] [--render-only <file>]

set -euo pipefail

PROFILE="petclinic-bootstrap"
REGION="eu-central-1"
ACCOUNT_ID="008093101263"
ENVIRONMENT="dev"
RENDER_ONLY=""

# Change the version and the checksum (release asset digest) together.
ESO_VERSION="v2.13.0"
ESO_SHA256="84f0890573d61dd9f7007c1772270d98a372248c74c2758be5c34ca863dedfad"
ESO_URL="https://github.com/external-secrets/external-secrets/releases/download/${ESO_VERSION}/external-secrets.yaml"
NAMESPACE="external-secrets"

usage() {
  cat <<EOF
Usage: $0 [options]

  --env          dev (default) or prod
  --render-only  write the final manifest to <file> and stop; no AWS or cluster access
  -h, --help     show this help
EOF
}

die() {
  echo "Error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env) ENVIRONMENT="${2:?--env needs a value}"; shift 2 ;;
    --render-only) RENDER_ONLY="${2:?--render-only needs a file}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done
[[ "$ENVIRONMENT" == "dev" || "$ENVIRONMENT" == "prod" ]] || die "--env must be dev or prod."

for tool in curl kubectl sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed or not on PATH."
done

install_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/k8s/platform/external-secrets/install"
[[ -f "$install_dir/kustomization.yaml" ]] || die "kustomization not found in $install_dir"

work_dir="$(mktemp -d)"
trap 'rm -rf -- "$work_dir"' EXIT

fetch_and_render() {
  echo "Downloading External Secrets Operator ${ESO_VERSION}"
  cp "$install_dir/kustomization.yaml" "$install_dir/namespace.yaml" "$work_dir/"
  curl -sSfL --max-time 120 -o "$work_dir/external-secrets.yaml" "$ESO_URL"
  actual_sha="$(sha256sum "$work_dir/external-secrets.yaml" | awk '{print $1}')"
  actual_sha="${actual_sha#\\}"
  [[ "$actual_sha" == "$ESO_SHA256" ]] || die "manifest checksum mismatch: got $actual_sha."
  kubectl kustomize "$work_dir" >"$work_dir/rendered.yaml"
  if grep -qE '(namespace: default$|namespace=default|\.default\.svc)' "$work_dir/rendered.yaml"; then
    die "the rendered manifest still refers to the default namespace."
  fi
}

if [[ -n "$RENDER_ONLY" ]]; then
  fetch_and_render
  cp "$work_dir/rendered.yaml" "$RENDER_ONLY"
  echo "Rendered manifest written to $RENDER_ONLY"
  exit 0
fi

command -v aws >/dev/null 2>&1 || die "aws is not installed or not on PATH."
if [[ -n "${AWS_PROFILE:-}" && "$AWS_PROFILE" != "$PROFILE" ]]; then
  die "AWS_PROFILE is '$AWS_PROFILE'; this script only runs with '$PROFILE'. Unset it and retry."
fi
export AWS_PROFILE="$PROFILE"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"

CLUSTER="petclinic-${ENVIRONMENT}"
CONTEXT="arn:aws:eks:${REGION}:${ACCOUNT_ID}:cluster/${CLUSTER}"
ROLE_NAME="${CLUSTER}-eso-role"

# Windows builds of aws and kubectl end lines with CR.
aws_text() { aws "$@" --region "$REGION" --output text | tr -d '\r'; }
kube() { kubectl --context "$CONTEXT" --request-timeout=60s "$@"; }

echo "[1/4] Checking AWS account, cluster and IAM role"
account="$(aws_text sts get-caller-identity --query Account)"
[[ "$account" == "$ACCOUNT_ID" ]] || die "profile $PROFILE is in account $account, expected $ACCOUNT_ID."
status="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.status)"
[[ "$status" == "ACTIVE" ]] || die "cluster $CLUSTER is '$status', expected ACTIVE."
endpoint="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.endpoint)"
aws_text iam get-role --role-name "$ROLE_NAME" --query Role.Arn >/dev/null ||
  die "IAM role $ROLE_NAME not found. Apply the $ENVIRONMENT Terraform environment first."

echo "[2/4] Checking Kubernetes context"
server="$(kubectl config view --minify --context "$CONTEXT" -o jsonpath='{.clusters[0].cluster.server}' | tr -d '\r')" ||
  die "context '$CONTEXT' not found. Run: aws eks update-kubeconfig --name $CLUSTER --region $REGION --profile $PROFILE (this switches your current context; see docs/secrets-management.md)"
[[ "$server" == "$endpoint" ]] || die "context '$CONTEXT' points at $server, not at the $CLUSTER endpoint."
kube get namespace kube-system >/dev/null ||
  die "cannot reach the cluster. Check that your public IP is in public_access_cidrs."

echo "[3/4] Applying CRDs and controllers"
fetch_and_render
# Server-side apply: several CRDs are too large for the client-side annotation.
kube apply --server-side --force-conflicts --field-manager=install-eso -f "$work_dir/rendered.yaml"

echo "[4/4] Verifying"
kube wait --for=condition=Established --timeout=120s \
  crd/externalsecrets.external-secrets.io crd/clustersecretstores.external-secrets.io
for deployment in external-secrets external-secrets-cert-controller external-secrets-webhook; do
  kube -n "$NAMESPACE" rollout status "deployment/$deployment" --timeout=300s
done
kube -n "$NAMESPACE" get pods

echo
echo "External Secrets Operator ${ESO_VERSION} is running in ${CLUSTER}."
echo "Next: kubectl --context $CONTEXT apply -k k8s/overlays/${ENVIRONMENT}/external-secrets"
