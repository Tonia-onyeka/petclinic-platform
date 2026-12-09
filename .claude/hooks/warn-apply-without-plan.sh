#!/usr/bin/env bash
# Hook: warn-apply-without-plan.sh (PreToolUse on Bash and PowerShell)
# Purpose: Asks the user to confirm EVERY 'terraform apply', with or without a saved plan file.
# Why: Apply changes real infrastructure, so every apply needs explicit approval.
#      Without a plan file it can make unexpected changes; the safe workflow is
#      plan -out plan.out → review → apply plan.out.
#      A saved plan file does not remove the need for approval: the hook cannot tell
#      from the filename whether the plan was made with 'plan -destroy'.
#      This hook doesn't block — it returns a PreToolUse permission decision of
#      "ask", so Claude Code prompts the user before the command runs.
# How: Matches terraform / terraform.exe / terragrunt apply (case-insensitive,
#      optional -chdir=PATH, optional run-all). There is no exemption: chained commands,
#      -var-file, plan.out, timestamped plan-*.out, *.tfplan, arbitrary .out paths and
#      -auto-approve all get the confirmation prompt.
#      Emits JSON on stdout with permissionDecision "ask" and exits 0.
#      Fails closed (exit 2) if jq is missing, the input is empty or cannot be parsed.

set -euo pipefail

# Fail closed: without jq this hook cannot inspect the command, so block.
if ! command -v jq >/dev/null 2>&1; then
  echo "BLOCKED: jq is required by the warn-apply-without-plan safety hook but was not found on PATH." >&2
  echo "Install jq (e.g. 'choco install jq') and retry." >&2
  exit 2
fi

# Return a PreToolUse "ask" decision: Claude Code prompts the user with $1 as the reason.
# Only JSON goes to stdout here; the process exits 0 so the JSON is honoured.
ask_user() {
  if ! jq -n --arg reason "$1" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $reason}}'; then
    echo "BLOCKED: warn-apply-without-plan safety hook could not build its confirmation request." >&2
    exit 2
  fi
  exit 0
}

INPUT=$(cat)

# Empty input fails closed
if [ -z "$INPUT" ]; then
  echo "BLOCKED: warn-apply-without-plan safety hook received empty tool input." >&2
  exit 2
fi

# Fail closed on unparseable input
if ! COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null); then
  echo "BLOCKED: warn-apply-without-plan safety hook could not parse the tool input as JSON." >&2
  exit 2
fi

if [ -z "$COMMAND" ]; then
  exit 0
fi

# Terraform/Terragrunt prefix: binary (optionally .exe), optional -chdir=PATH
# (double-quoted, single-quoted or unquoted), optional run-all / run --all.
TF_PREFIX="(terraform|terragrunt)(\\.exe)?([[:space:]]+-chdir=(\"[^\"]*\"|'[^']*'|[^[:space:]]+))?([[:space:]]+(run-all|run[[:space:]]+--all))?"
APPLY_RE="${TF_PREFIX}[[:space:]]+apply([^[:alnum:]_-]|\$)"

# Check for terraform/terragrunt apply. No form is exempt, including a saved plan file.
if echo "$COMMAND" | grep -qiE "$APPLY_RE"; then
  # Check for -auto-approve flag (extra dangerous: skips Terraform's own confirmation)
  if echo "$COMMAND" | grep -qE '\-auto-approve'; then
    ask_user "WARNING: 'terraform apply -auto-approve' is risky, with or without a saved plan.

Recommended safe workflow:
  1. terraform plan -out plan.out
  2. Review the plan output
  3. terraform apply plan.out

Using -auto-approve skips Terraform's own confirmation prompt, so nothing re-checks
the changes before they are made. Approve only if you have reviewed what this will change."
  fi

  # Every other apply (with or without a plan file) — ask for confirmation
  ask_user "WARNING: Running 'terraform apply'. Every apply needs your approval.
If this applies a saved plan file, confirm it was reviewed and is not a destroy plan
(a plan made with 'plan -destroy' deletes resources).

Recommended workflow:
  1. terraform plan -out plan.out
  2. Review the plan
  3. terraform apply plan.out

If no plan file is given, Terraform re-plans at apply time, and the changes may
differ from what you reviewed."
fi

exit 0
