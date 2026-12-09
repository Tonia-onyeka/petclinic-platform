#!/usr/bin/env bash
# Hook: block-destroy.sh (PreToolUse on Bash and PowerShell)
# Purpose: Prevents Terraform/Terragrunt destroy from running. This is a HARD BLOCK.
# Why: Destroy is irreversible. In a shared AWS account, accidental destroy
#      can delete VPCs, EKS clusters, RDS databases — causing hours of downtime.
# How: Reads the tool input JSON from stdin, extracts the command, and matches
#      destroy forms for terraform, terraform.exe and terragrunt: case-insensitive,
#      optional -chdir=PATH (quoted or unquoted), optional run-all / run --all,
#      destroy / destroy-all, and apply -destroy. Exits 2 to deny execution.
#      'plan -destroy' and ordinary text containing 'destroy' are NOT matched.
#      Block messages go to stderr: Claude Code only shows stderr for exit 2.
#      Fails closed (exit 2) if jq is missing, the input is empty or cannot be parsed.

set -euo pipefail

# Fail closed: without jq this hook cannot inspect the command, so block.
if ! command -v jq >/dev/null 2>&1; then
  echo "BLOCKED: jq is required by the block-destroy safety hook but was not found on PATH." >&2
  echo "Install jq (e.g. 'choco install jq') and retry." >&2
  exit 2
fi

# Claude Code passes tool input as JSON on stdin
INPUT=$(cat)

# Empty input fails closed
if [ -z "$INPUT" ]; then
  echo "BLOCKED: block-destroy safety hook received empty tool input." >&2
  exit 2
fi

# Extract the command field from the JSON payload (fail closed on unparseable input)
if ! COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null); then
  echo "BLOCKED: block-destroy safety hook could not parse the tool input as JSON." >&2
  exit 2
fi

# If no command found, allow (not a command we care about)
if [ -z "$COMMAND" ]; then
  exit 0
fi

# Terraform/Terragrunt prefix: binary (optionally .exe), optional -chdir=PATH
# (double-quoted, single-quoted or unquoted), optional run-all / run --all.
TF_PREFIX="(terraform|terragrunt)(\\.exe)?([[:space:]]+-chdir=(\"[^\"]*\"|'[^']*'|[^[:space:]]+))?([[:space:]]+(run-all|run[[:space:]]+--all))?"
DESTROY_RE="${TF_PREFIX}[[:space:]]+(destroy|destroy-all)([^[:alnum:]_-]|\$)"
APPLY_DESTROY_RE="${TF_PREFIX}[[:space:]]+apply[[:space:]].*-destroy"

if echo "$COMMAND" | grep -qiE "$DESTROY_RE"; then
  echo "BLOCKED: 'terraform destroy' is not allowed via Claude Code." >&2
  echo "" >&2
  echo "Destroying infrastructure must be done manually with explicit human oversight:" >&2
  echo "  1. Run 'terraform plan -destroy' to review what will be destroyed" >&2
  echo "  2. Review the plan carefully" >&2
  echo "  3. Run 'terraform destroy' directly in your terminal (not via Claude)" >&2
  echo "" >&2
  echo "This safety hook exists because destroy is irreversible and can cause" >&2
  echo "significant downtime if run accidentally." >&2
  exit 2
fi

# Also catch 'terraform apply -destroy' (alternative destroy syntax)
if echo "$COMMAND" | grep -qiE "$APPLY_DESTROY_RE"; then
  echo "BLOCKED: 'terraform apply -destroy' is equivalent to 'terraform destroy'." >&2
  echo "" >&2
  echo "This syntax destroys all resources. Use your terminal directly if intentional." >&2
  exit 2
fi

# Block kubectl delete namespace on production
if echo "$COMMAND" | grep -qE 'kubectl\s+delete\s+(namespace|ns)\s+petclinic-prod'; then
  echo "BLOCKED: Deleting the production namespace is not allowed via Claude Code." >&2
  echo "" >&2
  echo "This would destroy ALL resources in petclinic-prod (deployments, services," >&2
  echo "configmaps, secrets, ingress, PVCs — everything)." >&2
  echo "" >&2
  echo "If you need to do this, run it directly in your terminal with full awareness." >&2
  exit 2
fi

# Block kubectl delete of critical resource types in production namespace
# This catches: kubectl delete deployment/service/ingress/secret/configmap/pvc in petclinic-prod
if echo "$COMMAND" | grep -qE 'kubectl\s+delete\s+(deployment|deploy|service|svc|ingress|ing|secret|configmap|cm|pvc|persistentvolumeclaim|daemonset|ds|statefulset|sts)\b' && \
   echo "$COMMAND" | grep -qE '(-n|--namespace)[= ]?petclinic-prod'; then
  RESOURCE_TYPE=$(echo "$COMMAND" | grep -oE '(deployment|deploy|service|svc|ingress|ing|secret|configmap|cm|pvc|persistentvolumeclaim|daemonset|ds|statefulset|sts)' | head -1)
  echo "BLOCKED: 'kubectl delete ${RESOURCE_TYPE}' in petclinic-prod is not allowed via Claude Code." >&2
  echo "" >&2
  echo "Deleting resources in production can cause downtime. If intentional:" >&2
  echo "  1. Run the command directly in your terminal" >&2
  echo "  2. Verify the impact first: kubectl get ${RESOURCE_TYPE} -n petclinic-prod" >&2
  exit 2
fi

# Allow all other commands
exit 0
