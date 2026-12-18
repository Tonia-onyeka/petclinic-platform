#!/usr/bin/env bash
# budget-alerts.sh — check the account-wide AWS Budget and add missing alerts.
#
# Spec: docs/technical-spec.md#budget-alerts
# Jira: PETPLAT-75
#
# Usage:
#   scripts/budget-alerts.sh check                                   (read-only)
#   BUDGET_ALERT_EMAIL=<EMAIL> scripts/budget-alerts.sh add          (writes to AWS)
#
# `add` only calls `aws budgets create-notification`. It never calls
# update-budget, so it does not send a new budget definition to AWS.
# Uses the ambient AWS credentials (e.g. AWS_PROFILE=petclinic-bootstrap).

set -euo pipefail

BUDGET_NAME="${BUDGET_NAME:-petclinic-new-account-monthly-budget}"
EXPECTED_LIMIT="5.0 USD"
TARGETS=("ACTUAL 50" "ACTUAL 80" "ACTUAL 85" "ACTUAL 100" "FORECASTED 100")

usage() {
  cat <<'EOF'
Usage: scripts/budget-alerts.sh check|add

  check   Show the budget guard rails and which alert targets exist (read-only)
  add     Create the missing targets; needs BUDGET_ALERT_EMAIL and a typed "yes"
EOF
}

die() { echo "error: $*" >&2; exit 1; }

case "${1:-}" in
  check|add) MODE="$1" ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
[[ $# -eq 1 ]] || { usage >&2; exit 2; }

command -v aws >/dev/null 2>&1 || die "aws not found in PATH"

if [[ "${MODE}" == "add" ]]; then
  EMAIL="${BUDGET_ALERT_EMAIL:-}"
  [[ "${EMAIL}" =~ ^[^[:space:],=@]+@[^[:space:],=@]+\.[^[:space:],=@]+$ ]] \
    || die "set BUDGET_ALERT_EMAIL to one valid email address"
fi

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text | tr -d '\r')"

# AWS CLI on Windows ends lines with CRLF.
budgets() {
  local op="$1"; shift
  aws budgets "${op}" --account-id "${ACCOUNT_ID}" --budget-name "${BUDGET_NAME}" "$@" | tr -d '\r'
}

# Everything that defines the budget, without spend or timestamps.
definition() {
  budgets describe-budget --output json --query \
    'Budget.[BudgetName,BudgetType,BudgetLimit,TimeUnit,TimePeriod,CostFilters,CostTypes,FilterExpression,Metrics,BillingViewArn]'
}

check_guard_rails() {
  local limit excluded
  limit="$(budgets describe-budget --output text \
    --query 'Budget.BudgetLimit.[Amount,Unit]' | tr '\t' ' ')"
  excluded="$(budgets describe-budget --output text \
    --query "Budget.FilterExpression.Not.Dimensions.[Key, join(',', sort(Values))]" | tr '\t' ' ')"
  [[ "${limit}" == "${EXPECTED_LIMIT}" ]] \
    || die "budget limit is '${limit}', expected '${EXPECTED_LIMIT}'"
  [[ "${excluded}" == "RECORD_TYPE Credit,Refund" ]] \
    || die "budget no longer excludes exactly credits and refunds"
  echo "Budget ${BUDGET_NAME}: limit ${limit}, credits and refunds excluded"
}

# One line per existing notification: "<type> <operator> <threshold> <threshold type>".
existing_notifications() {
  budgets describe-notifications-for-budget --output text --query \
    'Notifications[].[NotificationType,ComparisonOperator,Threshold,ThresholdType]' |
    awk '{ t = $3; sub(/\.0$/, "", t); u = ($4 == "" || $4 == "None") ? "PERCENTAGE" : $4; print $1, $2, t, u }'
}

# Fills MISSING with the targets that have no matching percentage notification.
report_targets() {
  local existing target type threshold count
  existing="$(existing_notifications)"
  MISSING=()
  for target in "${TARGETS[@]}"; do
    read -r type threshold <<<"${target}"
    if grep -qx "${type} GREATER_THAN ${threshold} PERCENTAGE" <<<"${existing}"; then
      count="$(budgets describe-subscribers-for-notification --output text \
        --query 'length(Subscribers)' \
        --notification "NotificationType=${type},ComparisonOperator=GREATER_THAN,Threshold=${threshold},ThresholdType=PERCENTAGE")"
      echo "  present  ${type} > ${threshold}%  (subscribers: ${count})"
    else
      echo "  MISSING  ${type} > ${threshold}%"
      MISSING+=("${target}")
    fi
  done
}

check_guard_rails
report_targets

if [[ "${MODE}" == "check" ]]; then
  [[ ${#MISSING[@]} -eq 0 ]] || exit 1
  exit 0
fi

if [[ ${#MISSING[@]} -eq 0 ]]; then
  echo "Nothing to create."
  exit 0
fi

echo "About to create ${#MISSING[@]} email notification(s) on ${BUDGET_NAME}."
read -r -p "Type yes to continue: " answer
[[ "${answer}" == "yes" ]] || die "aborted, nothing was changed"

before="$(definition)"
for target in "${MISSING[@]}"; do
  read -r type threshold <<<"${target}"
  budgets create-notification \
    --notification "NotificationType=${type},ComparisonOperator=GREATER_THAN,Threshold=${threshold},ThresholdType=PERCENTAGE" \
    --subscribers "SubscriptionType=EMAIL,Address=${EMAIL}"
  echo "Created ${type} > ${threshold}%"
done

[[ "$(definition)" == "${before}" ]] \
  || die "the budget definition differs from before; compare it with docs/technical-spec.md#budget-alerts"
echo "Budget definition unchanged."
report_targets
[[ ${#MISSING[@]} -eq 0 ]] || die "some targets are still missing"
