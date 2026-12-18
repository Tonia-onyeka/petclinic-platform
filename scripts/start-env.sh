#!/usr/bin/env bash
set -euo pipefail

#
# start-env.sh — Resume your AWS environment after stopping it
#
# Starts RDS and scales EKS node group back up.
# Waits for both to be ready before declaring success.
#
# Usage:
#   ./scripts/start-env.sh dev
#   ./scripts/start-env.sh prod
#

REGION="${AWS_DEFAULT_REGION:-eu-central-1}"

# Default node counts (adjust if your Terraform uses different values)
DEV_DESIRED_NODES=2
PROD_DESIRED_NODES=3
DEV_MAX_NODES=3
PROD_MAX_NODES=5

usage() {
  echo "Usage: $0 <environment>"
  echo "  environment: dev | prod"
  echo ""
  echo "Examples:"
  echo "  $0 dev      # Start dev environment"
  echo "  $0 prod     # Start prod environment"
  exit 1
}

if [[ $# -ne 1 ]]; then
  usage
fi

ENV="$1"
if [[ "$ENV" != "dev" && "$ENV" != "prod" ]]; then
  echo "Error: environment must be 'dev' or 'prod'"
  usage
fi

if [[ "$ENV" == "dev" ]]; then
  DESIRED_NODES=${DEV_DESIRED_NODES}
  MAX_NODES=${DEV_MAX_NODES}
else
  DESIRED_NODES=${PROD_DESIRED_NODES}
  MAX_NODES=${PROD_MAX_NODES}
fi

CLUSTER_NAME="petclinic-${ENV}"
NODEGROUP_NAME="petclinic-${ENV}-nodes"
RDS_INSTANCE_ID="petclinic-${ENV}-mysql"

echo "============================================"
echo "  Starting environment: ${ENV}"
echo "  Region: ${REGION}"
echo "============================================"
echo ""

# --- Start RDS Instance ---
echo "[1/2] Starting RDS instance: ${RDS_INSTANCE_ID}"

RDS_STATUS=$(aws rds describe-db-instances \
  --db-instance-identifier "${RDS_INSTANCE_ID}" \
  --region "${REGION}" \
  --query 'DBInstances[0].DBInstanceStatus' \
  --output text 2>/dev/null || echo "not-found")

case "${RDS_STATUS}" in
  stopped)
    aws rds start-db-instance \
      --db-instance-identifier "${RDS_INSTANCE_ID}" \
      --region "${REGION}" > /dev/null
    echo "  -> RDS start initiated. Waiting for it to become available..."
    echo "     (This typically takes 3-8 minutes)"
    aws rds wait db-instance-available \
      --db-instance-identifier "${RDS_INSTANCE_ID}" \
      --region "${REGION}" 2>/dev/null || true
    echo "  -> RDS is available."
    ;;
  available)
    echo "  -> RDS is already running. No action needed."
    ;;
  starting)
    echo "  -> RDS is already starting. Waiting..."
    aws rds wait db-instance-available \
      --db-instance-identifier "${RDS_INSTANCE_ID}" \
      --region "${REGION}" 2>/dev/null || true
    echo "  -> RDS is available."
    ;;
  not-found)
    echo "  -> RDS instance not found. Skipping."
    ;;
  *)
    echo "  -> RDS is in '${RDS_STATUS}' state. Cannot start now."
    ;;
esac

echo ""

# --- Scale EKS Node Group Back Up ---
echo "[2/2] Scaling EKS node group: ${NODEGROUP_NAME} (desired: ${DESIRED_NODES})"

NODEGROUP_EXISTS=$(aws eks describe-nodegroup \
  --cluster-name "${CLUSTER_NAME}" \
  --nodegroup-name "${NODEGROUP_NAME}" \
  --region "${REGION}" \
  --query 'nodegroup.status' \
  --output text 2>/dev/null || echo "not-found")

if [[ "${NODEGROUP_EXISTS}" == "not-found" ]]; then
  echo "  -> Node group not found. Skipping."
else
  CURRENT_DESIRED=$(aws eks describe-nodegroup \
    --cluster-name "${CLUSTER_NAME}" \
    --nodegroup-name "${NODEGROUP_NAME}" \
    --region "${REGION}" \
    --query 'nodegroup.scalingConfig.desiredSize' \
    --output text)

  if [[ "${CURRENT_DESIRED}" -ge "${DESIRED_NODES}" ]]; then
    echo "  -> Node group already has ${CURRENT_DESIRED} desired nodes. No action needed."
  else
    aws eks update-nodegroup-config \
      --cluster-name "${CLUSTER_NAME}" \
      --nodegroup-name "${NODEGROUP_NAME}" \
      --scaling-config "minSize=1,maxSize=${MAX_NODES},desiredSize=${DESIRED_NODES}" \
      --region "${REGION}" > /dev/null
    echo "  -> Scaling to ${DESIRED_NODES} nodes. Waiting for nodes to join..."
    echo "     (This typically takes 2-5 minutes)"

    # Wait for nodegroup to be ACTIVE
    aws eks wait nodegroup-active \
      --cluster-name "${CLUSTER_NAME}" \
      --nodegroup-name "${NODEGROUP_NAME}" \
      --region "${REGION}" 2>/dev/null || true
    echo "  -> Node group is active."
  fi
fi

# Karpenter (PETPLAT-73, dev only). Its nodes are not part of the managed node group.
# KUBE_CONTEXT selects the kubeconfig context; the default is the name update-kubeconfig creates.
karpenter_context() {
  local account
  account="$(aws sts get-caller-identity --query Account --output text | tr -d '\r')"
  echo "${KUBE_CONTEXT:-arn:aws:eks:${REGION}:${account}:cluster/${CLUSTER_NAME}}"
}

# stop-env.sh deletes the NodePool; put it back once the controller runs again.
restore_karpenter_nodepool() {
  local ctx repo
  local -a manifests
  ctx="$(karpenter_context)"
  if ! kubectl --context "${ctx}" --request-timeout=30s -n kube-system get deployment karpenter >/dev/null 2>&1; then
    echo "  -> Karpenter is not installed, or the cluster is unreachable with context ${ctx}. Skipping."
    return 0
  fi
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  manifests=(-f "${repo}/k8s/platform/karpenter/ec2nodeclass.yaml" -f "${repo}/k8s/platform/karpenter/nodepool.yaml")
  # The Spot NodePool (PETPLAT-74) comes back with the rest, when the manifest exists.
  if [[ -f "${repo}/k8s/platform/karpenter/nodepool-spot.yaml" ]]; then
    manifests+=(-f "${repo}/k8s/platform/karpenter/nodepool-spot.yaml")
  fi
  if kubectl --context "${ctx}" -n kube-system rollout status deployment/karpenter --timeout=5m &&
    kubectl --context "${ctx}" apply "${manifests[@]}"; then
    echo "  -> NodePools restored."
  else
    echo "  -> NodePool not restored. Run: scripts/install-karpenter.sh --nodepool" >&2
  fi
}

if [[ "$ENV" == "dev" ]]; then
  echo ""
  echo "Restoring the Karpenter NodePool"
  restore_karpenter_nodepool
fi

echo ""
echo "============================================"
echo "  Environment ${ENV} is ready."
echo ""
echo "  Update kubeconfig:"
echo "    aws eks update-kubeconfig --name ${CLUSTER_NAME} --region ${REGION}"
echo ""
echo "  Verify:"
echo "    kubectl get nodes"
echo "    kubectl get pods -n petclinic-${ENV}"
echo "============================================"
