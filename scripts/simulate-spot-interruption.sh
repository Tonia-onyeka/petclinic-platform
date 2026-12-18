#!/usr/bin/env bash
# simulate-spot-interruption.sh — send a Spot interruption warning for one Karpenter node to the
# interruption queue, to watch Karpenter cordon, drain and replace it (PETPLAT-74).
#
# This is a SIMULATION: the message goes straight to the SQS queue, so it exercises the controller's
# handling but not the EventBridge rule. The instance is not really interrupted; Karpenter itself
# terminates it after draining. It only accepts an instance that is a Spot instance owned by the
# petclinic-dev cluster and created by Karpenter. Runbook: docs/runbook.md. Decisions: ADR-0019.
#
# Usage:
#   scripts/simulate-spot-interruption.sh <instance-id>             show the message, send nothing
#   scripts/simulate-spot-interruption.sh <instance-id> --send      send it

set -euo pipefail

PROFILE="petclinic-bootstrap"
REGION="eu-central-1"
CLUSTER="petclinic-dev"
QUEUE_NAME="${CLUSTER}-karpenter"

usage() {
  echo "Usage: $0 <instance-id> [--send]"
}

die() {
  echo "Error: $*" >&2
  exit 1
}

INSTANCE_ID=""
SEND=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --send) SEND=true; shift ;;
    -h|--help) usage; exit 0 ;;
    i-*) INSTANCE_ID="$1"; shift ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done
[[ "$INSTANCE_ID" =~ ^i-[0-9a-f]{8,17}$ ]] || { usage >&2; die "an instance ID (i-...) is required."; }

for tool in aws; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed or not on PATH."
done

if [[ -n "${AWS_PROFILE:-}" && "$AWS_PROFILE" != "$PROFILE" ]]; then
  die "AWS_PROFILE is '$AWS_PROFILE'; this script only runs with '$PROFILE'. Unset it and retry."
fi
export AWS_PROFILE="$PROFILE"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"

# Windows builds of aws end lines with CR.
aws_text() { aws "$@" --region "$REGION" --output text | tr -d '\r'; }

# Only a Spot instance that Karpenter launched for this cluster, and that is running.
details="$(aws_text ec2 describe-instances --instance-ids "$INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].[InstanceLifecycle,State.Name,Placement.AvailabilityZone,Tags[?Key==`kubernetes.io/cluster/'"$CLUSTER"'`]|[0].Value,Tags[?Key==`karpenter.sh/nodepool`]|[0].Value]')" ||
  die "instance $INSTANCE_ID not found."
read -r lifecycle state zone owner nodepool <<<"$details"
[[ "$lifecycle" == "spot" ]] || die "$INSTANCE_ID is not a Spot instance (lifecycle: ${lifecycle})."
[[ "$state" == "running" ]] || die "$INSTANCE_ID is ${state}, not running."
[[ "$owner" == "owned" && -n "$nodepool" && "$nodepool" != "None" ]] ||
  die "$INSTANCE_ID is not a Karpenter node of $CLUSTER."

account="$(aws_text sts get-caller-identity --query Account)"
queue_url="$(aws_text sqs get-queue-url --queue-name "$QUEUE_NAME" --query QueueUrl)" ||
  die "queue $QUEUE_NAME not found."

now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
event_id="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || printf '%s-%s' "$$" "$RANDOM")"
message="$(printf '{"version":"0","id":"%s","detail-type":"EC2 Spot Instance Interruption Warning","source":"aws.ec2","account":"%s","time":"%s","region":"%s","resources":["arn:aws:ec2:%s:%s:instance/%s"],"detail":{"instance-id":"%s","instance-action":"terminate"}}' \
  "$event_id" "$account" "$now" "$REGION" "$zone" "$account" "$INSTANCE_ID" "$INSTANCE_ID")"

echo "Instance ${INSTANCE_ID} (NodePool ${nodepool}, ${zone}) is a running Spot node of ${CLUSTER}."
echo "Message for ${QUEUE_NAME}:"
echo "${message}" | sed -E "s/${account}/<account>/g"

if [[ "$SEND" != true ]]; then
  echo "Nothing sent. Run again with --send to send it."
  exit 0
fi

aws sqs send-message --queue-url "$queue_url" --message-body "$message" --region "$REGION" \
  --query MessageId --output text | tr -d '\r' | sed 's/^/Sent, message ID: /'
echo "Watch: kubectl -n kube-system logs deployment/karpenter -f"
