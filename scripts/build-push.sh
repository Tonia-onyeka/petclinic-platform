#!/usr/bin/env bash
# build-push.sh — build the 8 petclinic images for linux/arm64 and push them to ECR.
#
# JARs are built separately with Maven (no buildDocker profile):
#   ./mvnw clean install        (run in the application repo)
# This script then runs `docker buildx build --platform linux/arm64 --push`
# per service, using the application repo's shared docker/Dockerfile and each
# module's target/ directory as the build context.
#
# Spec: docs/technical-spec.md#docker-build
# Jira: PETPLAT-85
#
# Usage:
#   scripts/build-push.sh --app-dir <path> --tag <tag> [--env dev|prod]
#                         [--region <region>] [--service <name>]...
#
# Stops at the first failing service. Never uses the `latest` tag.

set -euo pipefail

REGION="eu-central-1"
ENVIRONMENT="dev"
APP_DIR=""
TAG=""
ONLY=()

# service-name:exposed-port (ports from docs/technical-spec.md service inventory;
# EXPOSE is metadata only — pom.xml values are known to be wrong for several services)
SERVICES=(
  "config-server:8888"
  "discovery-server:8761"
  "api-gateway:8080"
  "customers-service:8081"
  "visits-service:8082"
  "vets-service:8083"
  "genai-service:8084"
  "admin-server:9090"
)

usage() {
  cat <<'EOF'
Usage: scripts/build-push.sh --app-dir <path> --tag <tag> [options]

  --app-dir  Path to the application repo (spring-petclinic-microservices), JARs already built
  --tag      Image tag, e.g. the application commit SHA (never "latest")
  --env      dev (default) or prod
  --region   AWS region (default: eu-central-1)
  --service  Only this service (repeatable); default is all 8
  -h, --help Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app-dir) APP_DIR="${2:?--app-dir needs a value}"; shift 2 ;;
    --tag)     TAG="${2:?--tag needs a value}"; shift 2 ;;
    --env)     ENVIRONMENT="${2:?--env needs a value}"; shift 2 ;;
    --region)  REGION="${2:?--region needs a value}"; shift 2 ;;
    --service) ONLY+=("${2:?--service needs a value}"); shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "${APP_DIR}" && -d "${APP_DIR}" ]] || { echo "error: --app-dir missing or not a directory" >&2; exit 2; }
[[ -n "${TAG}" ]] || { echo "error: --tag is required" >&2; exit 2; }
[[ "${TAG}" != "latest" ]] || { echo "error: the 'latest' tag is not allowed" >&2; exit 2; }
[[ "${ENVIRONMENT}" == "dev" || "${ENVIRONMENT}" == "prod" ]] || { echo "error: --env must be dev or prod" >&2; exit 2; }

for cmd in aws docker; do
  command -v "${cmd}" >/dev/null 2>&1 || { echo "error: ${cmd} not found in PATH" >&2; exit 1; }
done

# Reject unknown --service names instead of silently building nothing.
if [[ ${#ONLY[@]} -gt 0 ]]; then
  for o in "${ONLY[@]}"; do
    known=0
    for entry in "${SERVICES[@]}"; do [[ "${entry%%:*}" == "${o}" ]] && known=1; done
    [[ ${known} -eq 1 ]] || { echo "error: unknown service: ${o}" >&2; exit 2; }
  done
fi

DOCKERFILE="${APP_DIR}/docker/Dockerfile"
[[ -f "${DOCKERFILE}" ]] || { echo "error: ${DOCKERFILE} not found" >&2; exit 1; }

ACCOUNT_ID="$(aws sts get-caller-identity --region "${REGION}" --query Account --output text)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

built=()
for entry in "${SERVICES[@]}"; do
  svc="${entry%%:*}"
  port="${entry##*:}"
  if [[ ${#ONLY[@]} -gt 0 ]]; then
    match=0; for o in "${ONLY[@]}"; do [[ "${o}" == "${svc}" ]] && match=1; done
    [[ ${match} -eq 1 ]] || continue
  fi

  ctx="${APP_DIR}/spring-petclinic-${svc}/target"
  # Discover the real JAR name (not assumed); skip sources/javadoc/tests jars.
  # *.jar.original is not matched by the *.jar glob. Loop avoids word splitting
  # and empty-array issues on macOS bash 3.2.
  jar_count=0
  jar_file=""
  for f in "${ctx}"/spring-petclinic-"${svc}"-*.jar; do
    [[ -f "${f}" ]] || continue
    case "${f}" in *-sources.jar|*-javadoc.jar|*-tests.jar) continue ;; esac
    jar_count=$((jar_count + 1))
    jar_file="${f}"
  done
  if [[ ${jar_count} -ne 1 ]]; then
    echo "error: ${svc}: expected exactly one JAR in ${ctx}, found ${jar_count} (run ./mvnw clean install first)" >&2
    exit 1
  fi
  artifact="$(basename "${jar_file}" .jar)"
  image="${REGISTRY}/petclinic-${ENVIRONMENT}/${svc}:${TAG}"

  echo "==> ${svc}: ${artifact}.jar -> ${image} (linux/arm64)"
  if ! docker buildx build \
        --platform linux/arm64 \
        -f "${DOCKERFILE}" \
        --build-arg "ARTIFACT_NAME=${artifact}" \
        --build-arg "EXPOSED_PORT=${port}" \
        -t "${image}" \
        --provenance=false \
        --push \
        "${ctx}"; then
    echo "error: build/push FAILED for ${svc}; stopping. Already pushed: ${built[*]:-none}" >&2
    exit 1
  fi
  built+=("${svc}")
done

echo "Pushed ${#built[@]} image(s) with tag ${TAG}: ${built[*]}"
