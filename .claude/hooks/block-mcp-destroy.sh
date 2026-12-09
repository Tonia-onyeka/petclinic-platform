#!/usr/bin/env bash
# Hook: block-mcp-destroy.sh (PreToolUse on MCP Terraform/Terragrunt execute tools)
# Purpose: Blocks destroy and apply -destroy requested through MCP Terraform/Terragrunt tools.
# Why: The Bash hooks catch 'terraform destroy' in shell commands, but an MCP tool
#      can run the same action without going through the shell.
# How: The MCP input schema could not be inspected in this environment, so the hook
#      does not assume a field name. It collects every string value inside
#      .tool_input and checks the combined text for:
#        - the word 'destroy' (also 'destroy-all'), e.g. 'destroy', 'destroy -auto-approve',
#          'run-all destroy', with any leading whitespace or extra arguments
#        - 'apply ... -destroy'
#      'plan -destroy' is allowed. Exits 2 to deny the call.
#      Block messages go to stderr: Claude Code only shows stderr for exit 2.
#      Fails closed (exit 2) if jq is missing, the input is empty or cannot be parsed,
#      or no string text is found in tool_input (the action cannot be identified).

set -euo pipefail

# Fail closed: without jq this hook cannot inspect the call, so block.
if ! command -v jq >/dev/null 2>&1; then
  echo "BLOCKED: jq is required by the block-mcp-destroy safety hook but was not found on PATH." >&2
  echo "Install jq (e.g. 'choco install jq') and retry." >&2
  exit 2
fi

INPUT=$(cat)

# Empty input fails closed
if [ -z "$INPUT" ]; then
  echo "BLOCKED: block-mcp-destroy safety hook received empty tool input." >&2
  exit 2
fi

# Collect all string values of tool_input, joined into one line (no field names assumed)
if ! TEXT=$(echo "$INPUT" | jq -r '[.tool_input | .. | strings] | join(" ")' 2>/dev/null); then
  echo "BLOCKED: block-mcp-destroy safety hook could not parse the tool input as JSON." >&2
  exit 2
fi

# Fail closed when no text can be identified
if [ -z "$(printf '%s' "$TEXT" | tr -d '[:space:]')" ]; then
  echo "BLOCKED: block-mcp-destroy safety hook found no command text in the tool input." >&2
  echo "The requested action cannot be identified, so it is not allowed." >&2
  exit 2
fi

DESTROY_WORD_RE='(^|[^[:alnum:]_-])destroy(-all)?([^[:alnum:]_-]|$)'
APPLY_DESTROY_RE='apply[[:space:]].*-destroy'

if echo "$TEXT" | grep -qiE "${DESTROY_WORD_RE}|${APPLY_DESTROY_RE}"; then
  echo "BLOCKED: 'destroy' via MCP Terraform tool is not allowed." >&2
  echo "" >&2
  echo "Destroying infrastructure must be done manually with explicit human oversight." >&2
  echo "Run 'terraform destroy' directly in your terminal (not via Claude Code)." >&2
  exit 2
fi

exit 0
