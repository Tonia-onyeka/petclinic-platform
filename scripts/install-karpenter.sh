#!/usr/bin/env bash
# install-karpenter.sh — install or upgrade Karpenter on the dev cluster.
#
# Prerequisites: terraform/modules/karpenter has been applied, the operator's IP is allowed on the
# EKS endpoint, and aws, kubectl and helm are installed. The current kubectl context is not changed.
#
# Spec: docs/technical-spec.md#karpenter-node-autoscaling
# Jira: PETPLAT-73. Procedure: docs/runbook.md. Decisions: ADR-0018.
#
# Usage:
#   scripts/install-karpenter.sh [--context <kube-context>]              CRDs and controller
#   scripts/install-karpenter.sh [--context <kube-context>] --nodepool   EC2NodeClass and NodePool
#   scripts/install-karpenter.sh [--context <kube-context>] --spot       Spot NodePool (PETPLAT-74, ADR-0019)

set -euo pipefail

PROFILE="petclinic-bootstrap"
REGION="eu-central-1"
CLUSTER="petclinic-dev"
NAMESPACE="kube-system"
ROLE_NAME="${CLUSTER}-karpenter-role"
QUEUE_NAME="${CLUSTER}-karpenter"
INSTANCE_PROFILE="${CLUSTER}-karpenter-node-profile"

# Change the version, the two checksums, the AMI alias and the IAM statements in
# terraform/modules/karpenter together (ADR-0018).
CHART_VERSION="1.14.5"
CRD_CHART_SHA256="ae2838c8bf4b317d046c7fa6d839c84b41b24731cc154856a7ed893d4c21f019"
APP_CHART_SHA256="701aa1f244db0512e3bb415fc533cfa0583d56cf2212866198cbc6a32ecbb0ef"
CHART_OCI="oci://public.ecr.aws/karpenter"

usage() {
  echo "Usage: $0 [--context <kube-context>] [--nodepool | --spot]"
}

die() {
  echo "Error: $*" >&2
  exit 1
}

CONTEXT=""
NODEPOOL_ONLY=false
SPOT_ONLY=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --context) CONTEXT="${2:?--context needs a value}"; shift 2 ;;
    --nodepool) NODEPOOL_ONLY=true; shift ;;
    --spot) SPOT_ONLY=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done

[[ "$NODEPOOL_ONLY" == true && "$SPOT_ONLY" == true ]] && { usage >&2; die "--nodepool and --spot cannot be combined."; }

for tool in aws kubectl helm sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed or not on PATH."
done

MANIFESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/k8s/platform/karpenter"
[[ -f "$MANIFESTS/values.yaml" ]] || die "values file not found in $MANIFESTS"

if [[ -n "${AWS_PROFILE:-}" && "$AWS_PROFILE" != "$PROFILE" ]]; then
  die "AWS_PROFILE is '$AWS_PROFILE'; this script only runs with '$PROFILE'. Unset it and retry."
fi
export AWS_PROFILE="$PROFILE"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"

# Windows builds of aws and kubectl end lines with CR.
aws_text() { aws "$@" --region "$REGION" --output text | tr -d '\r'; }
kube() { kubectl --context "$CONTEXT" --request-timeout=60s "$@"; }

echo "[1/4] Checking AWS resources and cluster access"
account="$(aws_text sts get-caller-identity --query Account)"
CONTEXT="${CONTEXT:-arn:aws:eks:${REGION}:${account}:cluster/${CLUSTER}}"
endpoint="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.endpoint)"
issuer="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.identity.oidc.issuer)"
role_arn="$(aws_text iam get-role --role-name "$ROLE_NAME" --query Role.Arn)" ||
  die "IAM role $ROLE_NAME not found. Apply the dev Terraform environment first."
trust="$(aws_text iam get-role --role-name "$ROLE_NAME" --query 'Role.AssumeRolePolicyDocument.Statement[].Principal.Federated')"
[[ "$trust" == *"${issuer#https://}"* ]] || die "role $ROLE_NAME does not trust this cluster's OIDC provider."
aws_text sqs get-queue-url --queue-name "$QUEUE_NAME" >/dev/null || die "queue $QUEUE_NAME not found."
aws_text iam get-instance-profile --instance-profile-name "$INSTANCE_PROFILE" --query InstanceProfile.Arn >/dev/null ||
  die "instance profile $INSTANCE_PROFILE not found."
server="$(kubectl config view --minify --context "$CONTEXT" -o jsonpath='{.clusters[0].cluster.server}' | tr -d '\r')" ||
  die "context '$CONTEXT' not found. Run: aws eks update-kubeconfig --name $CLUSTER --region $REGION --profile $PROFILE"
[[ "$server" == "$endpoint" ]] || die "context '$CONTEXT' does not point at the $CLUSTER endpoint."

if [[ "$NODEPOOL_ONLY" == true ]]; then
  echo "[2/4] Applying EC2NodeClass and NodePool"
  kube apply -f "$MANIFESTS/ec2nodeclass.yaml" -f "$MANIFESTS/nodepool.yaml"
  kube wait --for=condition=Ready ec2nodeclass/default --timeout=180s
  kube wait --for=condition=Ready nodepool/default --timeout=180s
  kube get ec2nodeclass,nodepool
  exit 0
fi

if [[ "$SPOT_ONLY" == true ]]; then
  echo "[2/4] Applying the Spot NodePool"
  aws_text iam get-role --role-name AWSServiceRoleForEC2Spot --query Role.Arn >/dev/null ||
    die "the EC2 Spot service-linked role does not exist. Apply the dev Terraform environment first (create_spot_service_linked_role)."
  kube get ec2nodeclass default >/dev/null || die "EC2NodeClass 'default' not found. Run with --nodepool first."
  kube apply -f "$MANIFESTS/nodepool-spot.yaml"
  kube wait --for=condition=Ready nodepool/spot --timeout=180s
  kube get nodepool
  exit 0
fi

echo "[2/4] Fetching charts ${CHART_VERSION}"
work_dir="$(mktemp -d)"
crd_chart="${work_dir}/karpenter-crd-${CHART_VERSION}.tgz"
app_chart="${work_dir}/karpenter-${CHART_VERSION}.tgz"
runtime_values="${work_dir}/runtime-values.yaml"
# Only the three files this script creates, then the then-empty directory.
trap 'rm -f -- "$crd_chart" "$app_chart" "$runtime_values"; rmdir -- "$work_dir"' EXIT

helm pull "${CHART_OCI}/karpenter-crd" --version "$CHART_VERSION" --destination "$work_dir" >/dev/null
helm pull "${CHART_OCI}/karpenter" --version "$CHART_VERSION" --destination "$work_dir" >/dev/null
printf '%s *%s\n%s *%s\n' "$CRD_CHART_SHA256" "$crd_chart" "$APP_CHART_SHA256" "$app_chart" |
  sha256sum --check --status || die "chart checksum mismatch."

echo "[3/4] Installing or upgrading CRDs and controller"
helm upgrade --install karpenter-crd "$crd_chart" \
  --kube-context "$CONTEXT" --namespace "$NAMESPACE" --wait --timeout 5m
printf 'serviceAccount:\n  annotations:\n    eks.amazonaws.com/role-arn: "%s"\n' "$role_arn" >"$runtime_values"
helm upgrade --install karpenter "$app_chart" \
  --kube-context "$CONTEXT" --namespace "$NAMESPACE" \
  --values "$MANIFESTS/values.yaml" --values "$runtime_values" \
  --skip-crds --wait --timeout 5m

echo "[4/4] Verifying"
kube -n "$NAMESPACE" rollout status deployment/karpenter --timeout=180s
kube -n "$NAMESPACE" get pods --selector app.kubernetes.io/name=karpenter
echo "Karpenter ${CHART_VERSION} is running. Run again with --nodepool to allow it to create nodes."
