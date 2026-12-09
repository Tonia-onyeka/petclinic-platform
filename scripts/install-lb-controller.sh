#!/usr/bin/env bash
# install-lb-controller.sh — install or upgrade the AWS Load Balancer Controller on the dev cluster.
#
# Prerequisites: the IRSA role from terraform/modules/lb-controller has been applied, the operator's
# IP is allowed on the EKS endpoint, and aws, kubectl and helm are installed.
# The script never changes the current kubectl context.
#
# Spec: docs/technical-spec.md#dns-and-ingress
# Jira: PETPLAT-29. Procedure: docs/runbook.md. Decisions: ADR-0016.
#
# Usage:
#   scripts/install-lb-controller.sh [--context <kube-context>]

set -euo pipefail

PROFILE="petclinic-bootstrap"
REGION="eu-central-1"
ACCOUNT_ID="008093101263"
CLUSTER="petclinic-dev"
CONTEXT="arn:aws:eks:${REGION}:${ACCOUNT_ID}:cluster/${CLUSTER}"

NAMESPACE="kube-system"
RELEASE="aws-load-balancer-controller"
SERVICE_ACCOUNT="aws-load-balancer-controller"
ROLE_NAME="${CLUSTER}-lb-controller-role"

# Controller v3.6.3. Change the version, the digest (from the repository index.yaml) and the two
# policy files in terraform/modules/lb-controller/ together (ADR-0016).
CHART_REPO_NAME="eks"
CHART_REPO_URL="https://aws.github.io/eks-charts"
CHART_VERSION="3.6.3"
CHART_SHA256="5c123ddd6a9f847963d98d513551a9d31f3645b663caca5b118c132dd7a49e76"

usage() {
  cat <<EOF
Usage: $0 [--context <kube-context>]

  --context  kubeconfig context of the ${CLUSTER} cluster
             (default: ${CONTEXT})
  -h, --help Show this help
EOF
}

die() {
  echo "Error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --context) CONTEXT="${2:?--context needs a value}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done

for tool in aws kubectl helm sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed or not on PATH."
done

VALUES_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/k8s/platform/aws-load-balancer-controller/values.yaml"
[[ -f "$VALUES_FILE" ]] || die "values file not found: $VALUES_FILE"

# The kubeconfig credential plugin reads AWS_PROFILE too.
if [[ -n "${AWS_PROFILE:-}" && "$AWS_PROFILE" != "$PROFILE" ]]; then
  die "AWS_PROFILE is '$AWS_PROFILE'; this script only runs with '$PROFILE'. Unset it and retry."
fi
export AWS_PROFILE="$PROFILE"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"

# Windows builds of aws and kubectl end lines with CR.
aws_text() { aws "$@" --region "$REGION" --output text | tr -d '\r'; }
kube() { kubectl --context "$CONTEXT" --request-timeout=30s "$@"; }

echo "[1/6] Checking AWS account and cluster"
account="$(aws_text sts get-caller-identity --query Account)"
[[ "$account" == "$ACCOUNT_ID" ]] || die "profile $PROFILE is in account $account, expected $ACCOUNT_ID."

status="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.status)"
[[ "$status" == "ACTIVE" ]] || die "cluster $CLUSTER is '$status', expected ACTIVE."

endpoint="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.endpoint)"
vpc_id="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.resourcesVpcConfig.vpcId)"
issuer="$(aws_text eks describe-cluster --name "$CLUSTER" --query cluster.identity.oidc.issuer)"
[[ "$vpc_id" == vpc-* ]] || die "could not read the VPC ID of $CLUSTER."

role_arn="$(aws_text iam get-role --role-name "$ROLE_NAME" --query Role.Arn)" ||
  die "IAM role $ROLE_NAME not found. Apply the dev Terraform environment first."
trust="$(aws_text iam get-role --role-name "$ROLE_NAME" --query 'Role.AssumeRolePolicyDocument.Statement[].Principal.Federated')"
[[ "$trust" == *"${issuer#https://}"* ]] ||
  die "role $ROLE_NAME does not trust the OIDC provider of the current cluster. Apply Terraform again."

echo "[2/6] Checking Kubernetes context"
server="$(kubectl config view --minify --context "$CONTEXT" -o jsonpath='{.clusters[0].cluster.server}' | tr -d '\r')" ||
  die "context '$CONTEXT' not found. Run: aws eks update-kubeconfig --name $CLUSTER --region $REGION --profile $PROFILE"
[[ "$server" == "$endpoint" ]] || die "context '$CONTEXT' points at $server, not at the $CLUSTER endpoint."
kube get namespace "$NAMESPACE" >/dev/null ||
  die "cannot reach the cluster. Check that your public IP is in public_access_cidrs (docs/runbook.md)."

echo "[3/6] Fetching chart ${CHART_VERSION}"
work_dir="$(mktemp -d)"
trap 'rm -rf -- "$work_dir"' EXIT

helm repo add "$CHART_REPO_NAME" "$CHART_REPO_URL" --force-update >/dev/null
helm repo update "$CHART_REPO_NAME" >/dev/null
helm pull "${CHART_REPO_NAME}/${RELEASE}" --version "$CHART_VERSION" --destination "$work_dir"
chart="${work_dir}/${RELEASE}-${CHART_VERSION}.tgz"
actual_sha="$(sha256sum "$chart" | awk '{print $1}')"
actual_sha="${actual_sha#\\}"
[[ "$actual_sha" == "$CHART_SHA256" ]] || die "chart checksum mismatch: got $actual_sha."
tar -xzf "$chart" -C "$work_dir"

echo "[4/6] Applying CRDs"
# Helm installs CRDs only on first install and never upgrades them, so apply them here.
kube apply --server-side --force-conflicts --field-manager=install-lb-controller \
  -f "${work_dir}/${RELEASE}/crds/"
kube wait --for=condition=Established --timeout=60s -f "${work_dir}/${RELEASE}/crds/"

echo "[5/6] Installing or upgrading release ${RELEASE} (VPC ${vpc_id})"
cat >"${work_dir}/runtime-values.yaml" <<EOF
vpcId: "${vpc_id}"
serviceAccount:
  annotations:
    eks.amazonaws.com/role-arn: "${role_arn}"
EOF

helm upgrade --install "$RELEASE" "$chart" \
  --kube-context "$CONTEXT" \
  --namespace "$NAMESPACE" \
  --values "$VALUES_FILE" \
  --values "${work_dir}/runtime-values.yaml" \
  --skip-crds \
  --wait --timeout 5m

echo "[6/6] Verifying"
kube -n "$NAMESPACE" rollout status "deployment/${RELEASE}" --timeout=180s
kube -n "$NAMESPACE" wait pod \
  --selector "app.kubernetes.io/name=${RELEASE},app.kubernetes.io/instance=${RELEASE}" \
  --for=condition=Ready --timeout=120s

annotation="$(kube -n "$NAMESPACE" get serviceaccount "$SERVICE_ACCOUNT" \
  -o jsonpath='{.metadata.annotations.eks\.amazonaws\.com/role-arn}' | tr -d '\r')" ||
  die "could not read service account $SERVICE_ACCOUNT."
[[ "$annotation" == "$role_arn" ]] || die "service account annotation is '$annotation', expected $role_arn."
kube get ingressclass alb >/dev/null || die "IngressClass 'alb' was not created."
kube -n "$NAMESPACE" get pods --selector "app.kubernetes.io/instance=${RELEASE}"

echo
echo "AWS Load Balancer Controller ${CHART_VERSION} is running in ${CLUSTER}."
echo "IAM permissions are only exercised when an Ingress is created: see docs/runbook.md to verify."
