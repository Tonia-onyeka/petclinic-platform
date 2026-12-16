#!/usr/bin/env bash
# validate-helm.sh — validate the generic Helm chart for all 8 services in dev and prod, locally.
#
# For each selected service/environment (default: all 16 combinations) it:
#   1. runs   helm lint     (service values file, then environment values file)
#   2. runs   helm template (release <service>-<env>, namespace petclinic-<env>)
#   3. checks the rendered manifests against the expected configuration (ports, ConfigMap keys and
#      values, the Deployment's envFrom reference, pod labels against selectors, secrets, probes,
#      init containers in full, replicas, HPA, PDB, and the exact set of resources) and fails on
#      REPLACE_WITH_* placeholders
#
# Optional checks, off by default (see --help): kubectl client dry-run, kubeconform schema check.
#
# Spec: docs/technical-spec.md#helm-charts   Jira: PETPLAT-110
#
# Needs only helm and standard shell tools. It does not contact AWS or a cluster unless you pass
# --kube-dry-run, and it never uses --dry-run=server. Rendered files go to a temporary directory
# outside the repository, removed on exit.
#
# LIMITATION: no YAML parser (yq, PyYAML) is assumed to be installed. YAML validity is established
# by helm (lint and template fail on invalid YAML). The assertions below are text-based checks on
# Helm's fixed output layout (awk and grep over one resource at a time). They are not a full YAML
# validation, and a change of chart layout can make them fail until they are updated.

set -euo pipefail

SERVICES=(config-server discovery-server api-gateway customers-service visits-service vets-service genai-service admin-server)
ENVIRONMENTS=(dev prod)

usage() {
  cat <<'EOF'
Usage: scripts/validate-helm.sh [--env dev|prod] [--service <name>] [options]

Validates helm/petclinic-service with helm-values/<service>.yaml followed by helm-values/<env>.yaml.
With no filters, all 16 combinations (8 services x 2 environments) are validated.

Filters:
  --env dev|prod        validate one environment only
  --service <name>      validate one service only. One of:
                        config-server discovery-server api-gateway customers-service
                        visits-service vets-service genai-service admin-server

Optional checks (off by default):
  --kube-dry-run        also run `kubectl apply --dry-run=client` on each rendered file. Opt-in only.
                        Reads the current kubeconfig context (never changes it) and may contact its API
                        server for discovery. Reported as SKIP when kubectl or a context is missing.
                        --dry-run=server is never used.
  --kubeconform         also run kubeconform against LOCAL schemas. Needs kubeconform on PATH and
                        --schema-dir; never downloads schemas. Reported as SKIP when unavailable.
  --schema-dir <dir>    local schema directory (layout of yannh/kubernetes-json-schema) for --kubeconform.
                        A relative path is resolved from the directory you run the script in.

  -h, --help            show this help

Exit status: 0 all selected checks passed (skips do not fail), 1 a check failed, 2 usage or setup error.
A failure is reported for any rendered REPLACE_WITH_* placeholder: replace them in helm-values/ first.
EOF
}

die() { echo "error: $*" >&2; exit 2; }

# ---- arguments ---------------------------------------------------------------------------
SEL_ENV=""
SEL_SVC=""
KUBE_DRY_RUN=0
KUBECONFORM=0
SCHEMA_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)        [[ $# -ge 2 ]] || die "--env needs a value (dev or prod)"; SEL_ENV="$2"; shift 2 ;;
    --service)    [[ $# -ge 2 ]] || die "--service needs a service name"; SEL_SVC="$2"; shift 2 ;;
    --kube-dry-run) KUBE_DRY_RUN=1; shift ;;
    --kubeconform)  KUBECONFORM=1; shift ;;
    --schema-dir) [[ $# -ge 2 ]] || die "--schema-dir needs a directory"; SCHEMA_DIR="$2"; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; die "unknown argument: $1" ;;
  esac
done

contains() { local needle="$1"; shift; local x; for x in "$@"; do [[ "$x" == "$needle" ]] && return 0; done; return 1; }

if [[ -n "$SEL_ENV" ]]; then
  contains "$SEL_ENV" "${ENVIRONMENTS[@]}" || die "--env must be dev or prod (got: $SEL_ENV)"
  ENVIRONMENTS=("$SEL_ENV")
fi
if [[ -n "$SEL_SVC" ]]; then
  contains "$SEL_SVC" "${SERVICES[@]}" || die "unknown service: $SEL_SVC (see --help)"
  SERVICES=("$SEL_SVC")
fi

# ---- setup -------------------------------------------------------------------------------
# Resolve a relative --schema-dir against the caller's directory, before the script changes directory.
if [[ -n "$SCHEMA_DIR" && -d "$SCHEMA_DIR" ]]; then SCHEMA_DIR="$(cd "$SCHEMA_DIR" && pwd)"; fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
CHART="helm/petclinic-service"
VALUES="helm-values"

command -v helm >/dev/null 2>&1 || die "helm is not installed or not on PATH"
[[ -f "$CHART/Chart.yaml" ]] || die "chart not found: $CHART"

TMP=""
cleanup() {
  # Only remove the directory this script created.
  if [[ -n "${TMP:-}" && -d "$TMP" && "$(basename "$TMP")" == validate-helm.* ]]; then
    rm -rf -- "$TMP"
  fi
}
trap cleanup EXIT

TMP="$(mktemp -d "${TMPDIR:-/tmp}/validate-helm.XXXXXX")"
case "$TMP" in "$ROOT"/*) die "temporary directory must be outside the repository: $TMP" ;; esac

# ---- expected configuration (service order matches SERVICES above) ------------------------
exp_port() {
  case "$1" in
    config-server) echo 8888 ;; discovery-server) echo 8761 ;; api-gateway) echo 8080 ;;
    customers-service) echo 8081 ;; visits-service) echo 8082 ;; vets-service) echo 8083 ;;
    genai-service) echo 8084 ;; admin-server) echo 9090 ;;
  esac
}
exp_inits() {
  case "$1" in
    config-server) echo 0 ;; discovery-server) echo 1 ;; api-gateway) echo 2 ;;
    customers-service) echo 2 ;; visits-service) echo 3 ;; vets-service) echo 2 ;;
    genai-service) echo 2 ;; admin-server) echo 2 ;;
  esac
}
is_db_service() { case "$1" in customers-service|visits-service|vets-service) return 0 ;; *) return 1 ;; esac; }
# Services whose Actuator runs on the internal management port 9091 (helm-values: management.port).
# Prometheus scrapes that port, and the probes (and, for api-gateway, the ALB health check) use it.
# genai-service has it in dev only (helm-values/dev.yaml). VENV is the environment being checked.
VENV=""
has_mgmt() {
  case "$1" in
    api-gateway|customers-service|visits-service|vets-service) return 0 ;;
    genai-service) [[ "$VENV" == dev ]] ;;
    *) return 1 ;;
  esac
}
# Services whose image can export traces, configured in dev only.
has_tracing() {
  [[ "$VENV" == dev ]] || return 1
  case "$1" in api-gateway|customers-service|visits-service|vets-service|genai-service) return 0 ;; *) return 1 ;; esac
}
exp_profiles() { if is_db_service "$1"; then echo "docker,mysql"; else echo "docker"; fi; }
# Prints a replica count, or "omitted" when an HPA owns the count (prod only).
exp_replicas() {
  local env="$1" svc="$2"
  if [[ "$env" == dev ]]; then echo 1; return; fi
  case "$svc" in
    config-server) echo 2 ;;
    discovery-server|admin-server) echo 1 ;;
    *) echo omitted ;;
  esac
}
# Prints "min max" for services with an HPA in prod; nothing otherwise.
exp_hpa() {
  local env="$1" svc="$2"
  [[ "$env" == prod ]] || return 0
  case "$svc" in
    api-gateway) echo "2 6" ;;
    customers-service|visits-service|vets-service) echo "2 4" ;;
    genai-service) echo "1 3" ;;
  esac
}
has_pdb() {
  [[ "$1" == prod ]] || return 1
  case "$2" in config-server|api-gateway|customers-service|visits-service|vets-service) return 0 ;; *) return 1 ;; esac
}
exp_probe_path() { # service probe
  if [[ "$1" == config-server ]]; then echo "/actuator/health"; return; fi
  case "$2" in
    startup) echo "/actuator/health" ;;
    readiness) echo "/actuator/health/readiness" ;;
    liveness) echo "/actuator/health/liveness" ;;
  esac
}
# Expected ConfigMap content. The datasource URL holds the environment's RDS endpoint, which is a
# placeholder until PETPLAT-109's values are filled in, so only its shape is checked (jdbc_url_ok).
exp_cm_keys() { # service -> sorted key list
  local k="SPRING_PROFILES_ACTIVE MANAGEMENT_ENDPOINTS_WEB_EXPOSURE_INCLUDE"
  if [[ "$1" == config-server ]]; then k="$k GIT_REPO"; else k="$k CONFIG_SERVER_URL"; fi
  [[ "$1" == api-gateway ]] && k="$k DISCOVERY_SERVER_URL"
  has_mgmt "$1" && k="$k MANAGEMENT_SERVER_PORT MANAGEMENT_METRICS_DISTRIBUTION_PERCENTILESHISTOGRAM_HTTP_SERVER_REQUESTS"
  [[ "$1" == genai-service && "$VENV" == dev ]] && k="$k SPRING_AUTOCONFIGURE_EXCLUDE"
  has_tracing "$1" && k="$k MANAGEMENT_TRACING_EXPORT_ZIPKIN_ENDPOINT"
  is_db_service "$1" && k="$k SPRING_DATASOURCE_URL"
  echo "$k" | tr ' ' '\n' | LC_ALL=C sort | paste -sd' ' -
}
exp_cm_value() { # service key -> expected value (not for SPRING_DATASOURCE_URL)
  case "$2" in
    SPRING_PROFILES_ACTIVE) exp_profiles "$1" ;;
    CONFIG_SERVER_URL) echo "http://config-server:8888" ;;
    DISCOVERY_SERVER_URL) echo "http://discovery-server:8761" ;;
    GIT_REPO) echo "https://github.com/spring-petclinic/spring-petclinic-microservices-config" ;;
    MANAGEMENT_ENDPOINTS_WEB_EXPOSURE_INCLUDE)
      if [[ "$1" == config-server ]]; then echo "health,info,metrics,prometheus"
      elif has_mgmt "$1"; then echo "health,prometheus"
      else echo "health"; fi ;;
    SPRING_AUTOCONFIGURE_EXCLUDE) echo "org.springframework.boot.tomcat.autoconfigure.actuate.web.server.TomcatReactiveManagementContextAutoConfiguration" ;;
    MANAGEMENT_SERVER_PORT) echo 9091 ;;
    MANAGEMENT_TRACING_EXPORT_ZIPKIN_ENDPOINT) echo "http://zipkin.tracing:9411/api/v2/spans" ;;
    MANAGEMENT_METRICS_DISTRIBUTION_PERCENTILESHISTOGRAM_HTTP_SERVER_REQUESTS) echo true ;;
  esac
}
# Expected init containers, in order, as init_records prints them.
init_rec() { # container-name wait-target(host:port)
  echo "$1|busybox:1.36|http://$2/actuator/health|false|ALL|false|100m|128Mi|500m|512Mi"
}
exp_init_records() { # service
  case "$1" in
    config-server) ;;
    discovery-server) init_rec wait-for-config-server config-server:8888 ;;
    visits-service)
      init_rec wait-for-config-server config-server:8888
      init_rec wait-for-discovery-server discovery-server:8761
      init_rec wait-for-customers-service customers-service:9091 ;;
    *)
      init_rec wait-for-config-server config-server:8888
      init_rec wait-for-discovery-server discovery-server:8761 ;;
  esac
}

# ---- text helpers over one rendered resource ----------------------------------------------
# Split rendered output into one file per resource kind: <dir>/<Kind>.yaml
# A second resource of the same kind becomes <Kind>.dupN.yaml, and a document that has content but
# no kind becomes unknown.yaml, so neither can hide: both show up in the resource-kind check.
split_docs() { # rendered-file out-dir
  mkdir -p "$2"
  awk -v dir="$2" 'BEGIN{n=0} /^---[[:space:]]*$/{n++; next} {print > (dir "/doc-" n ".yaml")}' "$1"
  local f k dest i=0
  for f in "$2"/doc-*.yaml; do
    [[ -e "$f" ]] || continue
    k="$(grep -m1 -E '^kind:' "$f" | sed 's/^kind: *//' || true)"
    if [[ -z "$k" ]]; then
      if grep -q -v -E '^[[:space:]]*(#.*)?$' "$f"; then k="unknown"; else rm -f "$f"; continue; fi
    fi
    dest="$2/$k.yaml"
    if [[ -e "$dest" ]]; then i=$((i + 1)); dest="$2/$k.dup$i.yaml"; fi
    mv -f "$f" "$dest"
  done
}
probe_path() { # deployment-file probe-name
  awk -v key="          $2Probe:" '
    $0==key {f=1; next}
    f && /^            httpGet:/ {h=1; next}
    f && h && /^              path:/ {print $2; exit}
    f && /^          [A-Za-z]/ {exit}' "$1"
}
probe_port() { # deployment-file probe-name
  awk -v key="          $2Probe:" '
    $0==key {f=1; next}
    f && /^            httpGet:/ {h=1; next}
    f && h && /^              port:/ {print $2; exit}
    f && /^          [A-Za-z]/ {exit}' "$1"
}
secret_ref_ok() { # deployment-file envName secretName key
  awk -v v="$2" -v s="$3" -v k="$4" '
    $0 ~ ("^            - name: " v "$") {f=1; next}
    f && /secretKeyRef:/ {r=1; next}
    f && r && /^                  name:/ {n=$2}
    f && r && /^                  key:/ {kk=$2; exit}
    f && /^            - name:/ {exit}
    END {exit !(n==s && kk==k)}' "$1"
}
init_count() { # deployment-file
  awk '/^      initContainers:/{f=1;next} /^      containers:/{f=0} f&&/^        - /{c++} END{print c+0}' "$1"
}
# One line per init container: name|image|wait target|allowPrivilegeEscalation|drop|readOnlyRootFilesystem|
# cpu request|memory request|cpu limit|memory limit. Relies on Helm's sorted-key layout (10-space keys).
init_records() { # deployment-file
  awk '
    function emit() { printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n", name, image, url, priv, drop, ro, rcpu, rmem, lcpu, lmem }
    function reset() { name=image=url=priv=drop=ro=rcpu=rmem=lcpu=lmem=""; sect=""; lvl="" }
    /^      initContainers:/ {f=1; next}
    /^      containers:/ { if (n) emit(); n=0; f=0; next }
    !f {next}
    {
      line=$0
      if (line ~ /^        - /) { if (n) emit(); n++; reset(); line="          " substr(line, 11) }
      if (line ~ /^          [A-Za-z]/) {
        sect=""
        if (line ~ /^          command:/) sect="cmd"
        else if (line ~ /^          resources:/) sect="res"
        else if (line ~ /^          securityContext:/) sect="sec"
        else if (line ~ /^          image: /) { sub(/^ +image: /, "", line); image=line }
        else if (line ~ /^          name: /) { sub(/^ +name: /, "", line); name=line }
      } else if (sect=="cmd") {
        if (match(line, /http:\/\/[^ ;]+/)) url=substr(line, RSTART, RLENGTH)
      } else if (sect=="res") {
        if (line ~ /^            limits:/) lvl="l"
        else if (line ~ /^            requests:/) lvl="r"
        else if (line ~ /^              cpu: /) { sub(/^ +cpu: /, "", line); if (lvl=="l") lcpu=line; else rcpu=line }
        else if (line ~ /^              memory: /) { sub(/^ +memory: /, "", line); if (lvl=="l") lmem=line; else rmem=line }
      } else if (sect=="sec") {
        if (line ~ /^            allowPrivilegeEscalation: /) { sub(/^ +allowPrivilegeEscalation: /, "", line); priv=line }
        else if (line ~ /^            readOnlyRootFilesystem: /) { sub(/^ +readOnlyRootFilesystem: /, "", line); ro=line }
        else if (line ~ /^              - /) { sub(/^ +- /, "", line); drop = (drop == "" ? line : drop "," line) }
      }
    }
    END { if (n && f) emit() }' "$1"
}
# The application container must take its environment from the ConfigMap named <name> (envFrom -> configMapRef).
envfrom_ok() { # deployment-file configmap-name
  awk -v n="$2" '
    /^      containers:/ {c=1; next}
    c && /^          envFrom:$/ {e=1; next}
    e && /^            - configMapRef:$/ {r=1; next}
    e && r && /^                name: / {if ($2==n) ok=1; exit}
    e && /^          [A-Za-z]/ {exit}
    END {exit !ok}' "$1"
}
# Pod template labels (spec.template.metadata.labels) must carry the selector label and part-of.
pod_label_ok() { # deployment-file service-name
  awk -v n="$2" '
    /^  template:$/ {t=1; next}
    t && /^      labels:$/ {l=1; next}
    l && /^        app.kubernetes.io\/name: / {if ($2==n) a=1}
    l && /^        app.kubernetes.io\/part-of: petclinic$/ {p=1}
    l && /^      [A-Za-z]/ {l=0; t=0}
    END {exit !(a && p)}' "$1"
}
# ConfigMap data: sorted key list, and one value with its surrounding quotes removed.
cm_keys() { # configmap-file
  awk '/^data:/{d=1;next} d&&/^  [A-Za-z_][A-Za-z0-9_]*:/{k=$1; sub(/:$/,"",k); print k}' "$1" | LC_ALL=C sort | paste -sd' ' -
}
cm_value() { # configmap-file key
  awk -v k="$2" '$1==k":" && /^  / {v=$0; sub(/^  [^:]+: */,"",v); gsub(/^"|"$/,"",v); print v; exit}' "$1"
}
jdbc_url_ok() { local re='^jdbc:mysql://[^:/]+:3306/petclinic$'; [[ "$1" =~ $re ]]; }
init_has_name() { # deployment-file init-container-name
  awk -v n="$2" '/^      initContainers:/{f=1;next} /^      containers:/{f=0} f&&$0 ~ ("^          name: " n "$"){ok=1} END{exit !ok}' "$1"
}
selector_ok() { # file service-name  (spec.selector ... app.kubernetes.io/name: <svc>)
  awk -v n="$2" '/^  selector:$/{f=1;c=0;next} f{c++; if($0 ~ ("app.kubernetes.io/name: " n "$")) ok=1; if(c>=2) exit} END{exit !ok}' "$1"
}
env_value() { # deployment-file: first replicas value or "omitted"
  awk '/^  replicas:/{print $2; f=1; exit} END{if(!f) print "omitted"}' "$1"
}
eq() { [[ "$1" == "$2" ]]; }

# ---- assertions ---------------------------------------------------------------------------
FAILS=()
NCHK=0
chk() { # description command...
  local msg="$1"; shift
  NCHK=$((NCHK + 1))
  if ! "$@" >/dev/null 2>&1; then FAILS+=("$msg"); fi
}

assert_rendered() { # env service docs-dir rendered-file
  local env="$1" svc="$2" d="$3" all="$4"
  VENV="$env"
  local port inits reps hpa pdb a e
  port="$(exp_port "$svc")"; inits="$(exp_inits "$svc")"
  reps="$(exp_replicas "$env" "$svc")"; hpa="$(exp_hpa "$env" "$svc")"
  local dep="$d/Deployment.yaml" svcf="$d/Service.yaml" cm="$d/ConfigMap.yaml"

  # Placeholders must be gone.
  local ph
  ph="$(grep -o 'REPLACE_WITH_[A-Z0-9_]*' "$all" | sort -u | paste -sd' ' - || true)"
  NCHK=$((NCHK + 1))
  [[ -z "$ph" ]] || FAILS+=("unresolved placeholders in rendered output: $ph")

  # Exactly the expected set of resources.
  local want_kinds="ConfigMap Deployment Service ServiceAccount"
  [[ -n "$hpa" ]] && want_kinds="$want_kinds HorizontalPodAutoscaler"
  has_pdb "$env" "$svc" && want_kinds="$want_kinds PodDisruptionBudget"
  want_kinds="$(echo "$want_kinds" | tr ' ' '\n' | sort | paste -sd' ' -)"
  a="$(for f in "$d"/*.yaml; do [[ -e "$f" ]] && basename "$f" .yaml; done | sort | paste -sd' ' - || true)"
  chk "resource kinds: expected [$want_kinds], got [$a]" eq "$a" "$want_kinds"
  [[ -f "$dep" && -f "$svcf" && -f "$cm" ]] || { FAILS+=("Deployment, Service or ConfigMap missing: remaining assertions skipped"); return 0; }

  # Names and namespaces.
  local f
  for f in "$d"/*.yaml; do
    chk "$(basename "$f"): metadata.name is not $svc" grep -q -E "^  name: $svc\$" "$f"
    chk "$(basename "$f"): namespace is not petclinic-$env" grep -q -E "^  namespace: petclinic-$env\$" "$f"
  done

  # Selectors match across Deployment and Service (and PDB).
  chk "Deployment selector is not app.kubernetes.io/name: $svc" selector_ok "$dep" "$svc"
  chk "Service selector is not app.kubernetes.io/name: $svc" selector_ok "$svcf" "$svc"
  # The pods must actually carry the labels those selectors match, and take their environment from the ConfigMap.
  chk "Deployment pod template labels lack app.kubernetes.io/name: $svc or part-of: petclinic" pod_label_ok "$dep" "$svc"
  chk "Deployment does not take its environment from ConfigMap $svc (envFrom configMapRef)" envfrom_ok "$dep" "$svc"

  # Image: environment registry path, service name, never latest.
  chk "image does not contain petclinic-$env/$svc:" grep -q -E "^          image: .*petclinic-$env/$svc:[^ ]+\$" "$dep"
  chk "image uses the latest tag" bash -c "! grep -q -E '^ *image: .*:latest\$' '$dep'"

  # Ports: container port named http, Service port and targetPort.
  chk "container port: expected name http / containerPort $port" bash -c "grep -A1 -E '^            - name: http\$' '$dep' | grep -q -E '^              containerPort: $port\$'"
  chk "Service: expected port $port" grep -q -E "^      port: $port\$" "$svcf"
  chk "Service: expected targetPort http" grep -q -E "^      targetPort: http\$" "$svcf"
  chk "Service: expected port name http" grep -q -E "^    - name: http\$" "$svcf"
  # Management port: only the services listed in has_mgmt have it, as a named container port and Service
  # port 9091, and their probes use it.
  local mp="http"
  if has_mgmt "$svc"; then
    mp="management"
    chk "$svc: container port management 9091 missing" bash -c "grep -A1 -E '^            - name: management\$' '$dep' | grep -q -E '^              containerPort: 9091\$'"
    chk "$svc: Service port management 9091 (targetPort management) missing" bash -c "grep -A2 -E '^    - name: management\$' '$svcf' | grep -q -E '^      port: 9091\$' && grep -A2 -E '^    - name: management\$' '$svcf' | grep -q -E '^      targetPort: management\$'"
  else
    chk "$svc: must not have a management container port" bash -c "! grep -q -E '^            - name: management\$' '$dep'"
    chk "$svc: must not have a management Service port" bash -c "! grep -q -E '^    - name: management\$' '$svcf'"
  fi

  # ConfigMap: exactly the expected keys (an extra or missing key fails), each with its expected value.
  # SPRING_DATASOURCE_URL carries the RDS endpoint, so only its shape is checked.
  local ck want_ck key got_v want_v
  want_ck="$(exp_cm_keys "$svc")"; ck="$(cm_keys "$cm")"
  chk "ConfigMap keys: expected [$want_ck], got [$ck]" eq "$ck" "$want_ck"
  for key in $want_ck; do
    got_v="$(cm_value "$cm" "$key")"
    if [[ "$key" == SPRING_DATASOURCE_URL ]]; then
      chk "ConfigMap $key: expected jdbc:mysql://<host>:3306/petclinic, got \"$got_v\"" jdbc_url_ok "$got_v"
    else
      want_v="$(exp_cm_value "$svc" "$key")"
      chk "ConfigMap $key: expected \"$want_v\", got \"$got_v\"" eq "$got_v" "$want_v"
    fi
  done

  # Secret references.
  local nsec
  nsec="$(grep -c 'secretKeyRef:' "$dep" || true)"
  if is_db_service "$svc"; then
    chk "$svc: expected 2 secretKeyRef entries, got $nsec" eq "$nsec" 2
    chk "$svc: SPRING_DATASOURCE_USERNAME must come from rds-credentials key username" secret_ref_ok "$dep" SPRING_DATASOURCE_USERNAME rds-credentials username
    chk "$svc: SPRING_DATASOURCE_PASSWORD must come from rds-credentials key password" secret_ref_ok "$dep" SPRING_DATASOURCE_PASSWORD rds-credentials password
  elif [[ "$svc" == genai-service ]]; then
    chk "genai-service: expected 1 secretKeyRef entry, got $nsec" eq "$nsec" 1
    chk "genai-service: OPENAI_API_KEY must come from openai-api-key key OPENAI_API_KEY" secret_ref_ok "$dep" OPENAI_API_KEY openai-api-key OPENAI_API_KEY
  else
    chk "$svc: expected no secretKeyRef, got $nsec" eq "$nsec" 0
  fi

  # Probes.
  local p
  for p in startup readiness liveness; do
    e="$(exp_probe_path "$svc" "$p")"; a="$(probe_path "$dep" "$p")"
    chk "$svc: $p probe path expected $e, got ${a:-none}" eq "$a" "$e"
    a="$(probe_port "$dep" "$p")"
    chk "$svc: $p probe port expected $mp, got ${a:-none}" eq "$a" "$mp"
  done

  # Init containers: the count, then every init container in full (name, image, wait target, security
  # settings, requests and limits), in order.
  a="$(init_count "$dep")"
  chk "$svc: init containers expected $inits, got $a" eq "$a" "$inits"
  local want_i got_i
  want_i="$(exp_init_records "$svc")"; got_i="$(init_records "$dep")"
  NCHK=$((NCHK + 1))
  if [[ "$got_i" != "$want_i" ]]; then
    FAILS+=("$svc: init containers differ (name|image|wait target|allowPrivilegeEscalation|drop|readOnlyRootFilesystem|cpu req|mem req|cpu limit|mem limit): expected [$(printf '%s\n' "$want_i" | paste -sd';' -)] got [$(printf '%s\n' "$got_i" | paste -sd';' -)]")
  fi
  if [[ "$svc" == visits-service ]]; then
    chk "visits-service: wait-for-customers-service init container missing" init_has_name "$dep" wait-for-customers-service
  fi

  # Replicas.
  a="$(env_value "$dep")"
  chk "$svc ($env): replicas expected $reps, got $a" eq "$a" "$reps"

  # HPA.
  if [[ -n "$hpa" ]]; then
    local hmin hmax; hmin="${hpa% *}"; hmax="${hpa#* }"
    local h="$d/HorizontalPodAutoscaler.yaml"
    if [[ -f "$h" ]]; then
      chk "HPA: apiVersion is not autoscaling/v2" grep -q -E '^apiVersion: autoscaling/v2$' "$h"
      chk "HPA: scaleTargetRef is not Deployment $svc" bash -c "grep -A3 -E '^  scaleTargetRef:\$' '$h' | grep -q -E '^    name: $svc\$'"
      chk "HPA: minReplicas expected $hmin" grep -q -E "^  minReplicas: $hmin\$" "$h"
      chk "HPA: maxReplicas expected $hmax" grep -q -E "^  maxReplicas: $hmax\$" "$h"
      chk "HPA: expected exactly one metric (cpu)" eq "$(grep -c -E '^    - type: ' "$h" || true)" 1
      chk "HPA: expected a cpu Utilization metric" grep -q -E '^        name: cpu$' "$h"
      chk "HPA: expected averageUtilization 70" grep -q -E '^          averageUtilization: 70$' "$h"
      chk "HPA: memory metric must not be present" bash -c "! grep -q -E '^        name: memory\$' '$h'"
    fi
  fi

  # PDB.
  if has_pdb "$env" "$svc"; then
    local b="$d/PodDisruptionBudget.yaml"
    if [[ -f "$b" ]]; then
      chk "PDB: apiVersion is not policy/v1" grep -q -E '^apiVersion: policy/v1$' "$b"
      chk "PDB: minAvailable expected 1" grep -q -E '^  minAvailable: 1$' "$b"
      chk "PDB: maxUnavailable must not be set" bash -c "! grep -q -E '^  maxUnavailable:' '$b'"
      chk "PDB: selector is not app.kubernetes.io/name: $svc" selector_ok "$b" "$svc"
    fi
  fi
}

# ---- optional checks ----------------------------------------------------------------------
KUBE_STATE="off"   # off | ready | unavailable
KUBE_REASON=""
if [[ $KUBE_DRY_RUN -eq 1 ]]; then
  if ! command -v kubectl >/dev/null 2>&1; then
    KUBE_STATE="unavailable"; KUBE_REASON="kubectl not found on PATH"
  elif ! KUBE_CTX="$(kubectl config current-context 2>/dev/null)" || [[ -z "$KUBE_CTX" ]]; then
    KUBE_STATE="unavailable"; KUBE_REASON="no kubeconfig current context"
  else
    KUBE_STATE="ready"
    echo "note: --kube-dry-run uses the current kubeconfig context '$KUBE_CTX' (not changed) and may contact its API server for discovery. Only --dry-run=client is used."
  fi
fi

CONF_STATE="off"
CONF_REASON=""
if [[ $KUBECONFORM -eq 1 ]]; then
  if ! command -v kubeconform >/dev/null 2>&1; then
    CONF_STATE="unavailable"; CONF_REASON="kubeconform not found on PATH"
  elif [[ -z "$SCHEMA_DIR" ]]; then
    CONF_STATE="unavailable"; CONF_REASON="--schema-dir is required (schemas are never downloaded)"
  elif [[ ! -d "$SCHEMA_DIR" ]]; then
    CONF_STATE="unavailable"; CONF_REASON="schema directory not found: $SCHEMA_DIR"
  else
    CONF_STATE="ready"
  fi
fi

# ---- main loop ----------------------------------------------------------------------------
TOTAL=0; PASSED=0; FAILED=0
FAILED_LIST=()

echo "Validating ${#SERVICES[@]} service(s) x ${#ENVIRONMENTS[@]} environment(s) with $(helm version --short 2>/dev/null | head -1)"
echo

for env in "${ENVIRONMENTS[@]}"; do
  for svc in "${SERVICES[@]}"; do
    TOTAL=$((TOTAL + 1))
    label="$env/$svc"
    FAILS=(); NCHK=0
    DETAILS=()
    svc_file="$VALUES/$svc.yaml"; env_file="$VALUES/$env.yaml"
    base="$TMP/$env-$svc"

    if [[ ! -f "$svc_file" || ! -f "$env_file" ]]; then
      FAILS+=("values file missing: $svc_file or $env_file")
    else
      # 1. lint
      if ! helm lint "$CHART" -f "$svc_file" -f "$env_file" >"$base.lint.txt" 2>&1; then
        FAILS+=("helm lint failed: $(grep -E 'ERROR|Error' "$base.lint.txt" | head -3 | tr '\n' ' ')")
      fi
      # 2. template
      if helm template "$svc-$env" "$CHART" -f "$svc_file" -f "$env_file" -n "petclinic-$env" >"$base.yaml" 2>"$base.err"; then
        # 3. assertions
        split_docs "$base.yaml" "$base.d"
        assert_rendered "$env" "$svc" "$base.d" "$base.yaml"
        # optional: kubectl client dry-run
        case "$KUBE_STATE" in
          ready)
            if kubectl apply --dry-run=client -f "$base.yaml" >"$base.kube.txt" 2>&1; then
              DETAILS+=("kube dry-run (client): PASS")
            else
              FAILS+=("kubectl dry-run=client failed: $(head -2 "$base.kube.txt" | tr '\n' ' ')")
            fi ;;
          unavailable) DETAILS+=("kube dry-run: SKIP ($KUBE_REASON)") ;;
        esac
        # optional: kubeconform with local schemas
        case "$CONF_STATE" in
          ready)
            if kubeconform -strict -summary -schema-location "$SCHEMA_DIR/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json" "$base.yaml" >"$base.conf.txt" 2>&1; then
              DETAILS+=("kubeconform: PASS")
            else
              FAILS+=("kubeconform failed: $(head -2 "$base.conf.txt" | tr '\n' ' ')")
            fi ;;
          unavailable) DETAILS+=("kubeconform: SKIP ($CONF_REASON)") ;;
        esac
      else
        FAILS+=("helm template failed: $(head -3 "$base.err" | tr '\n' ' ')")
      fi
    fi

    if [[ ${#FAILS[@]} -eq 0 ]]; then
      PASSED=$((PASSED + 1))
      echo "[PASS] $label  (lint, template, $NCHK assertions)"
    else
      FAILED=$((FAILED + 1)); FAILED_LIST+=("$label")
      echo "[FAIL] $label  (${#FAILS[@]} problem(s), $NCHK assertions run)"
      for m in "${FAILS[@]}"; do echo "         - $m"; done
    fi
    if [[ ${#DETAILS[@]} -gt 0 ]]; then
      for m in "${DETAILS[@]}"; do echo "         $m"; done
    fi
  done
done

echo
echo "Summary: $TOTAL combination(s), $PASSED passed, $FAILED failed"
[[ $KUBE_DRY_RUN -eq 1 && "$KUBE_STATE" == unavailable ]] && echo "Skipped: kubectl client dry-run ($KUBE_REASON). A skip is not a pass."
[[ $KUBECONFORM -eq 1 && "$CONF_STATE" == unavailable ]] && echo "Skipped: kubeconform ($CONF_REASON). A skip is not a pass."
[[ $KUBE_DRY_RUN -eq 0 ]] && echo "Not run: kubectl client dry-run (opt in with --kube-dry-run)."
echo "Note: assertions are text-based checks on Helm's output, not full YAML validation; YAML validity relies on helm."
if [[ $FAILED -gt 0 ]]; then
  echo "Failed: ${FAILED_LIST[*]}"
  exit 1
fi
exit 0
