#!/usr/bin/env bash
# Hook: block-dangerous-rm.sh (PreToolUse on Bash and PowerShell)
# Purpose: Blocks forceful or recursive deletion of protected infrastructure directories,
#          the project root, wildcards, and '.' / '..' / '/'.
# Why: Accidentally deleting terraform/, k8s/, or .github/ means losing all
#      infrastructure code. Git can recover it, but the blast radius of an
#      accidental recursive delete is too high to leave unguarded.
# How: Quotes are removed, then the command is split into segments on ; & | ( ).
#      Each delete command (rm, rmdir, rd, del, erase, Remove-Item, ri) is examined.
#      A delete is 'forceful' if it has a recursive or force flag (-rf, -r, -f,
#      --recursive, --force, -Recurse, -Force, /s). A forceful delete is blocked when
#      a target is a wildcard, '.', '..', '/', the project root, contains an unexpanded
#      $ or backtick, or has a protected directory name as any path component.
#      A forceful delete after 'cd' into a protected directory is also blocked.
#      Non-forceful deletes of single files are allowed.
#      Block messages go to stderr: Claude Code only shows stderr for exit 2.
#      Fails closed (exit 2) if jq is missing, the input is empty or cannot be parsed.

set -euo pipefail

PROTECTED_DIRS=(terraform k8s helm helm-values .github docs scripts .claude)
DELETE_CMDS=" rm rmdir rd del erase remove-item ri "
CD_CMDS=" cd pushd set-location sl "

# Fail closed: without jq this hook cannot inspect the command, so block.
if ! command -v jq >/dev/null 2>&1; then
  echo "BLOCKED: jq is required by the block-dangerous-rm safety hook but was not found on PATH." >&2
  echo "Install jq (e.g. 'choco install jq') and retry." >&2
  exit 2
fi

INPUT=$(cat)

# Empty input fails closed
if [ -z "$INPUT" ]; then
  echo "BLOCKED: block-dangerous-rm safety hook received empty tool input." >&2
  exit 2
fi

# Fail closed on unparseable input
if ! COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null); then
  echo "BLOCKED: block-dangerous-rm safety hook could not parse the tool input as JSON." >&2
  exit 2
fi

if [ -z "$COMMAND" ]; then
  exit 0
fi

# Project root forms (POSIX and Windows), so absolute root deletes are caught too.
ROOT_FORMS=()
if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
  ROOT_FORMS+=("$CLAUDE_PROJECT_DIR")
  if command -v cygpath >/dev/null 2>&1; then
    ROOT_FORMS+=("$(cygpath -u "$CLAUDE_PROJECT_DIR" 2>/dev/null || true)")
    ROOT_FORMS+=("$(cygpath -m "$CLAUDE_PROJECT_DIR" 2>/dev/null || true)")
  fi
fi

lc() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

block() {
  echo "BLOCKED: $1" >&2
  echo "" >&2
  echo "This directory contains critical infrastructure code (or is the project root)." >&2
  echo "If you need to remove specific files, delete them individually." >&2
  echo "If you need to reset a directory, use 'git checkout -- <dir>/'." >&2
  exit 2
}

# A flag makes a delete forceful if it is recursive or force (POSIX, PowerShell or cmd style).
is_forceful_flag() {
  local f
  f=$(lc "$1")
  case "$f" in
    --recursive|--force|/s) return 0 ;;
    -*)
      if [[ "$f" =~ ^-[a-z]*[rf][a-z]*$ ]]; then return 0; fi
      ;;
  esac
  return 1
}

# Sets PROTECTED_HIT if a path component is a protected directory name.
PROTECTED_HIT=""
is_protected_component() {
  local d
  for d in "${PROTECTED_DIRS[@]}"; do
    if [ "$1" = "$d" ]; then PROTECTED_HIT="$d"; return 0; fi
  done
  return 1
}

# Sets BLOCK_WHY and returns 0 if a delete target is dangerous.
target_is_dangerous() {
  local raw="$1" t r comp
  case "$raw" in
    *\$*|*\`*)
      BLOCK_WHY="unexpanded variable or command substitution; the target cannot be verified"
      return 0 ;;
    .|..|./|../|\*|./\*|/|~|~/|.\*|*/..)
      BLOCK_WHY="wildcard, '.', '..' or '/' target"
      return 0 ;;
  esac
  t="${raw//\\//}"
  for r in "${ROOT_FORMS[@]}"; do
    r="${r%/}"
    [ -n "$r" ] || continue
    case "$t" in
      "$r"|"$r/"|"$r/."|"$r/*")
        BLOCK_WHY="the project root"
        return 0 ;;
    esac
  done
  local PARTS=()
  IFS='/' read -r -a PARTS <<< "$t" || true
  for comp in "${PARTS[@]}"; do
    if is_protected_component "$comp"; then
      BLOCK_WHY="protected directory '${PROTECTED_HIT}/'"
      return 0
    fi
  done
  return 1
}

# Split on command separators so each command is checked on its own.
SEGMENTS=$(printf '%s' "$COMMAND" | tr -d "\"'" | tr ';&|()' '\n\n\n\n\n')

FORCEFUL=0
CD_PROTECTED=0
while IFS= read -r seg; do
  TOK=()
  read -r -a TOK <<< "$seg" || true
  n=${#TOK[@]}
  [ "$n" -gt 0 ] || continue

  # Track 'cd' into a protected directory
  first=$(lc "${TOK[0]}")
  if [[ "$CD_CMDS" == *" $first "* ]] && [ "$n" -ge 2 ]; then
    cdt="${TOK[1]//\\//}"
    CP=()
    IFS='/' read -r -a CP <<< "$cdt" || true
    for comp in "${CP[@]}"; do
      if is_protected_component "$comp"; then CD_PROTECTED=1; fi
    done
  fi

  # Find the delete command in this segment
  del_idx=-1
  for ((i = 0; i < n; i++)); do
    tok_lc=$(lc "${TOK[$i]}")
    if [[ "$DELETE_CMDS" == *" $tok_lc "* ]]; then del_idx=$i; break; fi
  done
  [ "$del_idx" -ge 0 ] || continue

  seg_forceful=0
  targets=()
  for ((j = del_idx + 1; j < n; j++)); do
    a="${TOK[$j]}"
    if [[ "$a" == -* || "$a" =~ ^/[a-zA-Z]$ ]]; then
      if is_forceful_flag "$a"; then seg_forceful=1; fi
    else
      targets+=("$a")
    fi
  done

  if [ "$seg_forceful" -eq 1 ]; then
    FORCEFUL=1
    for a in "${targets[@]}"; do
      if target_is_dangerous "$a"; then
        block "Cannot recursively delete '${a}' (${BLOCK_WHY})."
      fi
    done
  fi
done <<< "$SEGMENTS"

if [ "$CD_PROTECTED" -eq 1 ] && [ "$FORCEFUL" -eq 1 ]; then
  block "Recursive delete after changing into a protected directory."
fi

# Allow all other commands
exit 0
