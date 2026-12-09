#!/usr/bin/env bash
# Hook: block-secret-commit.sh (PreToolUse on Bash and PowerShell)
# Purpose: Blocks git add/commit of files that may contain secrets, and broad staging.
# Why: Committing .env files, *.tfvars, credentials, or key files to git is a
#      security incident. Once pushed, secrets are in git history forever
#      (even after deletion). Prevention is much cheaper than rotation.
# How: Checks if the command is a git add or git commit (also with -C / -c options),
#      then blocks:
#        - bulk staging: '.', '-A', '--all', '-u', '*', ':/'
#        - 'git add' of a directory or non-existing path inside terraform/
#          (terraform directories can hold local state, tfvars and plan files)
#        - 'git commit -a', '--all', '-am', '-ma' (stages all tracked changes)
#        - secret-like filenames anywhere in the command
#      Quoted text (for example commit messages) is removed before git flags are checked.
#      Block messages go to stderr: Claude Code only shows stderr for exit 2.
#      Fails closed (exit 2) if jq is missing, the input is empty or cannot be parsed.

set -euo pipefail

PROJ="${CLAUDE_PROJECT_DIR:-.}"
PROTECTED_GIT_DIR="terraform"

lc() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# Fail closed: without jq this hook cannot inspect the command, so block.
if ! command -v jq >/dev/null 2>&1; then
  echo "BLOCKED: jq is required by the block-secret-commit safety hook but was not found on PATH." >&2
  echo "Install jq (e.g. 'choco install jq') and retry." >&2
  exit 2
fi

INPUT=$(cat)

# Empty input fails closed
if [ -z "$INPUT" ]; then
  echo "BLOCKED: block-secret-commit safety hook received empty tool input." >&2
  exit 2
fi

# Fail closed on unparseable input
if ! COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null); then
  echo "BLOCKED: block-secret-commit safety hook could not parse the tool input as JSON." >&2
  exit 2
fi

if [ -z "$COMMAND" ]; then
  exit 0
fi

# Remove quoted text (commit messages etc.) before checking git flags,
# so a '-a' inside a message is not mistaken for a flag.
STRIPPED=$(printf '%s' "$COMMAND" | sed -E "s/\"[^\"]*\"//g; s/'[^']*'//g")
SEGMENTS=$(printf '%s' "$STRIPPED" | tr ';&|()' '\n\n\n\n\n')

while IFS= read -r seg; do
  TOK=()
  read -r -a TOK <<< "$seg" || true
  n=${#TOK[@]}
  [ "$n" -gt 0 ] || continue

  # Locate 'git', then skip global options -C <dir> / -c <cfg>
  gi=-1
  for ((i = 0; i < n; i++)); do
    if [ "$(lc "${TOK[$i]}")" = "git" ]; then gi=$i; break; fi
  done
  [ "$gi" -ge 0 ] || continue
  k=$((gi + 1))
  while [ "$k" -lt "$n" ] && { [ "${TOK[$k]}" = "-C" ] || [ "${TOK[$k]}" = "-c" ]; }; do
    k=$((k + 2))
  done
  [ "$k" -lt "$n" ] || continue
  sub=$(lc "${TOK[$k]}")

  if [ "$sub" = "commit" ]; then
    for ((j = k + 1; j < n; j++)); do
      a="${TOK[$j]}"
      if [ "$a" = "--all" ] || [[ "$a" =~ ^-[a-zA-Z]*a[a-zA-Z]*$ ]]; then
        echo "BLOCKED: 'git commit -a' / '--all' stages every tracked change, bypassing explicit file selection." >&2
        echo "" >&2
        echo "Stage files by name, then commit without -a:" >&2
        echo "  git add <file> [<file> ...] && git commit -m \"...\"" >&2
        exit 2
      fi
    done
  elif [ "$sub" = "add" ]; then
    for ((j = k + 1; j < n; j++)); do
      a="${TOK[$j]}"
      case "$a" in
        .|./|-A|--all|-u|--update|'*'|:/|:)
          echo "BLOCKED: '${a}' in git add can accidentally stage secret files." >&2
          echo "" >&2
          echo "Instead, add files explicitly by name:" >&2
          echo "  git add terraform/modules/vpc/main.tf terraform/modules/vpc/variables.tf" >&2
          echo "" >&2
          echo "This protects against accidentally committing .env, .tfvars, .pem, etc." >&2
          exit 2 ;;
      esac
      # Options such as -f or -- are not paths
      if [[ "$a" == -* ]]; then continue; fi
      if [[ "$a" == *'*'* ]]; then
        echo "BLOCKED: glob '${a}' in git add may stage files you have not reviewed." >&2
        echo "Add the files explicitly by name." >&2
        exit 2
      fi
      norm="${a//\\//}"
      norm="${norm%/}"
      PARTS=()
      IFS='/' read -r -a PARTS <<< "$norm" || true
      for comp in "${PARTS[@]}"; do
        if [ "$comp" = "$PROTECTED_GIT_DIR" ]; then
          if [ ! -f "$PROJ/$norm" ] || [[ "$a" == */ ]]; then
            echo "BLOCKED: 'git add ${a}' stages a directory or unknown path inside ${PROTECTED_GIT_DIR}/." >&2
            echo "" >&2
            echo "terraform/ directories can contain local state, tfvars and plan files." >&2
            echo "Add the specific existing files you reviewed, one by one." >&2
            exit 2
          fi
          break
        fi
      done
    done
  fi
done <<< "$SEGMENTS"

# BLOCK: secret-like filenames anywhere in the command
# These patterns match actual secret FILES, not infrastructure code about secrets
SECRET_FILE_PATTERNS=(
  '\.env($|\s|/)'           # .env files (but not .envrc)
  '\.tfvars($|\s)'          # terraform.tfvars (actual secrets)
  '\.pem($|\s)'             # PEM certificates/keys
  '\.key($|\s)'             # Private key files
  '\.p12($|\s)'             # PKCS12 keystores
  '\.pfx($|\s)'             # PFX certificates
  'kubeconfig'              # Kubernetes config with cluster creds
  'aws-credentials'         # AWS credential files
  'credentials\.json'       # Service account credentials
  'credentials\.yaml'       # Credential files
)

if echo "$COMMAND" | grep -qiE 'git\s+(add|commit)'; then
  for pattern in "${SECRET_FILE_PATTERNS[@]}"; do
    if echo "$COMMAND" | grep -qiE "$pattern"; then
      echo "BLOCKED: Detected potential secret file in git command." >&2
      echo "" >&2
      echo "The command appears to stage or commit a file matching: ${pattern}" >&2
      echo "" >&2
      echo "Files that may contain secrets should NEVER be committed to git." >&2
      echo "Instead:" >&2
      echo "  - Add the file to .gitignore" >&2
      echo "  - Store secrets in AWS Secrets Manager" >&2
      echo "  - Use terraform.tfvars.example with placeholder values" >&2
      echo "" >&2
      echo "If this is a false positive, run the git command directly in your terminal." >&2
      exit 2
    fi
  done
fi

exit 0
