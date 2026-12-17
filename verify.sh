#!/usr/bin/env bash
set -uo pipefail

CONFIG=./verify.env
SUITE=all
VERBOSE=false
ALLOW_DESTRUCTIVE=false
STRICT=false
JSON_REPORT=
JUNIT_REPORT=

usage() {
  cat <<'USAGE'
Usage: ./verify.sh [-c FILE] [--suite lab1|lab2|lab3|lab4|lab5|lab6|all]
                   [-v|--verbose] [--allow-destructive] [--strict]
                   [--json FILE] [--junit FILE]
USAGE
}

while (($#)); do
  case "$1" in
    -c|--config) CONFIG=${2:?Missing config file}; shift 2 ;;
    --suite) SUITE=${2:?Missing suite}; shift 2 ;;
    -v|--verbose) VERBOSE=true; shift ;;
    --allow-destructive) ALLOW_DESTRUCTIVE=true; shift ;;
    --strict) STRICT=true; shift ;;
    --json) JSON_REPORT=${2:?Missing JSON path}; shift 2 ;;
    --junit) JUNIT_REPORT=${2:?Missing JUnit path}; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ ! -f "$CONFIG" ]]; then
  printf 'Configuration file not found: %s\n' "$CONFIG" >&2
  exit 2
fi
# shellcheck source=/dev/null
source "$CONFIG"

RESULTS=()
FAILURES=0
VERBOSE=${VERBOSE:-false}
ALLOW_DESTRUCTIVE=${ALLOW_DESTRUCTIVE:-false}
STRICT=${STRICT:-false}

record() {
  local status=$1 suite=$2 message=$3
  RESULTS+=("$status|$suite|$message")
  printf '[%s] %s: %s\n' "$status" "$suite" "$message"
  [[ $status != FAIL ]] || FAILURES=$((FAILURES + 1))
}

pass() { record PASS "$1" "$2"; }
fail() { record FAIL "$1" "$2"; }
skip() { record SKIP "$1" "$2"; }

note() {
  if [[ "$VERBOSE" == true ]]; then printf '  -> %s\n' "$*"; fi
}

file_exists() {
  [[ -f "$1" ]] || { fail "$2" "required file is missing: $1"; return 1; }
  pass "$2" "found $1"
}

check_lab1() {
  local suite=lab1
  file_exists docker-compose.yml "$suite" || true
  file_exists frontend/Dockerfile "$suite" || true
  file_exists backend/Dockerfile "$suite" || true
  file_exists frontend/nginx.conf "$suite" || true
  if [[ -f docker-compose.yml ]] && command -v docker >/dev/null 2>&1; then
    if docker compose -f "$COMPOSE_FILE" config --quiet; then
      pass "$suite" "Compose configuration is valid"
    else
      fail "$suite" "docker compose config failed"
    fi
  else
    skip "$suite" "Docker CLI unavailable; Compose syntax not checked"
  fi
  if [[ -n "${NGINX_CONTAINER:-}" ]] && command -v docker >/dev/null 2>&1; then
    if docker exec "$NGINX_CONTAINER" nginx -t; then
      pass "$suite" "Nginx configuration is valid in $NGINX_CONTAINER"
    else
      fail "$suite" "nginx -t failed in $NGINX_CONTAINER"
    fi
  elif command -v docker >/dev/null 2>&1 &&
       docker compose -f "$COMPOSE_FILE" ps --status running "$FRONTEND_SERVICE" --quiet 2>/dev/null | grep -q .; then
    if docker compose -f "$COMPOSE_FILE" exec -T "$FRONTEND_SERVICE" nginx -t; then
      pass "$suite" "Nginx configuration is valid in $FRONTEND_SERVICE"
    else
      fail "$suite" "nginx -t failed in $FRONTEND_SERVICE"
    fi
  elif command -v nginx >/dev/null 2>&1; then
    if nginx -t; then pass "$suite" "host Nginx configuration is valid"
    else fail "$suite" "host nginx -t failed"; fi
  else
    skip "$suite" "no running Nginx container or host Nginx binary found"
  fi
  if curl -fsS --max-time 3 "$NGINX_URL/health" >/dev/null 2>&1; then
    pass "$suite" "reverse proxy health endpoint responds at $NGINX_URL"
    if curl -fsS --max-time 3 "$NGINX_URL/api/tasks" >/dev/null 2>&1; then
      pass "$suite" "proxied TaskFlow API responds"
    else
      fail "$suite" "proxy is reachable but /api/tasks failed"
    fi
  else
    skip "$suite" "application is not running at $NGINX_URL"
  fi
}

check_lab2() {
  local suite=lab2
  if command -v docker >/dev/null 2>&1; then
    local image
    for image in "$REGISTRY_FRONTEND_IMAGE" "$REGISTRY_BACKEND_IMAGE"; do
      if docker image inspect "$image" >/dev/null 2>&1; then
        pass "$suite" "image exists locally: $image"
      else
        skip "$suite" "image not present locally: $image"
      fi
    done
  else
    skip "$suite" "Docker CLI unavailable; image checks skipped"
  fi
  if [[ -z "$VM_PUBLIC_IP" || -z "$VM_SSH_USER" || -z "$VM_SSH_KEY" ]]; then
    skip "$suite" "set VM_PUBLIC_IP, VM_SSH_USER, and VM_SSH_KEY in $CONFIG for VM checks"
    return
  fi
  if ! command -v ssh >/dev/null 2>&1; then
    skip "$suite" "ssh client unavailable"
    return
  fi
  if [[ ! -f "$VM_SSH_KEY" ]]; then
    fail "$suite" "SSH key file does not exist: $VM_SSH_KEY"
    return
  fi
  local ssh_opts=(-i "$VM_SSH_KEY" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new)
  if ssh "${ssh_opts[@]}" "$VM_SSH_USER@$VM_PUBLIC_IP" 'docker ps --format "{{.Names}}"'; then
    pass "$suite" "SSH and remote Docker are reachable"
  else
    fail "$suite" "could not query Docker on $VM_PUBLIC_IP"
  fi
  if curl -fsS --max-time 5 "http://$VM_PUBLIC_IP/" >/dev/null 2>&1; then
    pass "$suite" "VM web endpoint responds"
  else
    fail "$suite" "VM web endpoint did not respond at http://$VM_PUBLIC_IP/"
  fi
}

check_lab3() {
  local suite=lab3
  if ! command -v terraform >/dev/null 2>&1; then
    skip "$suite" "Terraform CLI unavailable"
    return
  fi
  if terraform -chdir="$TF_DIR" fmt -check -recursive; then
    pass "$suite" "Terraform files are formatted"
  else
    fail "$suite" "terraform fmt -check failed"
  fi
  if terraform -chdir="$TF_DIR" init -backend=false -input=false -no-color >/dev/null; then
    if terraform -chdir="$TF_DIR" validate -no-color; then
      pass "$suite" "Terraform configuration validates"
    else
      fail "$suite" "terraform validate failed"
    fi
    if [[ "$TF_EXPECT_DESTROYED" == true ]]; then
      if [[ -s "$TF_DESTROY_LOG" ]]; then
        pass "$suite" "destroy log exists at $TF_DESTROY_LOG"
      else
        fail "$suite" "TF_EXPECT_DESTROYED=true but destroy log is missing or empty"
      fi
      if terraform -chdir="$TF_DIR" state list >/dev/null 2>&1; then
        local state
        state=$(terraform -chdir="$TF_DIR" state list)
        if [[ -z "$state" ]]; then pass "$suite" "Terraform state has no managed resources"
        else fail "$suite" "resources remain in Terraform state"; fi
      else
        pass "$suite" "no Terraform state remains after teardown"
      fi
    elif [[ -f "$TF_DIR/terraform.tfstate" ]]; then
      if terraform -chdir="$TF_DIR" plan -detailed-exitcode -input=false -no-color >/dev/null; then
        pass "$suite" "Terraform state has no drift"
      else
        local code=$?
        if [[ $code -eq 2 ]]; then fail "$suite" "Terraform reports drift"
        else fail "$suite" "Terraform plan failed (exit $code)"; fi
      fi
    else
      skip "$suite" "no state found; apply the configuration or set TF_EXPECT_DESTROYED=true after teardown"
    fi
  else
    fail "$suite" "terraform init failed"
  fi
}

check_lab4() {
  local suite=lab4
  if ! command -v kubectl >/dev/null 2>&1; then
    skip "$suite" "kubectl unavailable"
    return
  fi
  if ! kubectl cluster-info >/dev/null 2>&1; then
    skip "$suite" "no reachable Kubernetes cluster is configured"
    return
  fi
  if kubectl apply --dry-run=client --validate=false -f "$K8S_DIR" >/dev/null; then
    pass "$suite" "Kubernetes manifests pass client-side dry run"
  else
    fail "$suite" "Kubernetes manifest dry run failed"
    return
  fi
  if ! kubectl get deployment "$K8S_FRONTEND_DEPLOYMENT" -n "$K8S_NAMESPACE" >/dev/null 2>&1; then
    skip "$suite" "frontend deployment is not installed in namespace $K8S_NAMESPACE"
    return
  fi
  local ready
  ready=$(kubectl get deployment "$K8S_FRONTEND_DEPLOYMENT" -n "$K8S_NAMESPACE" -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  if [[ ${ready:-0} -ge $K8S_MIN_REPLICAS ]]; then
    pass "$suite" "$ready frontend replicas are Ready"
  else
    fail "$suite" "only ${ready:-0} frontend replicas are Ready; need $K8S_MIN_REPLICAS"
  fi
}

check_helm_lifecycle() {
  local suite=lab5 namespace release=ssed-verify-$$
  namespace=$release
  local cleaned=false
  cleanup_helm() {
    if [[ "$cleaned" != true ]]; then
      helm uninstall "$release" -n "$namespace" --wait >/dev/null 2>&1 || true
      kubectl delete namespace "$namespace" --wait=false >/dev/null 2>&1 || true
    fi
  }
  trap cleanup_helm RETURN
  if ! helm upgrade --install "$release" "$HELM_CHART" -n "$namespace" --create-namespace \
    --set image.tag="$HELM_V1_TAG" --wait --timeout 120s; then
    fail "$suite" "Helm install of $HELM_V1_TAG failed"
    return
  fi
  local revision
  revision=$(helm history "$release" -n "$namespace" -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)[-1]["revision"])' 2>/dev/null || echo 0)
  [[ "$revision" == 1 ]] && pass "$suite" "initial release is revision 1" || fail "$suite" "initial revision was $revision, expected 1"
  if ! helm upgrade "$release" "$HELM_CHART" -n "$namespace" --set image.tag="$HELM_V2_TAG" --wait --timeout 120s; then
    fail "$suite" "Helm upgrade to $HELM_V2_TAG failed"
    return
  fi
  revision=$(helm history "$release" -n "$namespace" -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)[-1]["revision"])' 2>/dev/null || echo 0)
  [[ "$revision" == 2 ]] && pass "$suite" "upgrade is revision 2" || fail "$suite" "upgrade revision was $revision, expected 2"
  if helm rollback "$release" 1 -n "$namespace" --wait --timeout 120s; then
    revision=$(helm history "$release" -n "$namespace" -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)[-1]["revision"])' 2>/dev/null || echo 0)
    [[ "$revision" == 3 ]] && pass "$suite" "rollback created revision 3" || fail "$suite" "rollback revision was $revision, expected 3"
  else
    fail "$suite" "Helm rollback to revision 1 failed"
    return
  fi
  if helm uninstall "$release" -n "$namespace" --wait; then
    cleaned=true
    kubectl delete namespace "$namespace" --wait=false >/dev/null 2>&1 || true
    pass "$suite" "temporary Helm release was uninstalled"
  else
    fail "$suite" "Helm uninstall failed"
  fi
  trap - RETURN
}

check_lab5() {
  local suite=lab5
  if ! command -v helm >/dev/null 2>&1; then
    skip "$suite" "Helm CLI unavailable"
    return
  fi
  if helm lint --strict "$HELM_CHART"; then
    pass "$suite" "chart passes helm lint --strict"
  else
    fail "$suite" "helm lint --strict failed"
    return
  fi
  if [[ "$ALLOW_DESTRUCTIVE" == true ]]; then
    if ! command -v kubectl >/dev/null 2>&1; then
      skip "$suite" "kubectl unavailable; destructive lifecycle not run"
    elif ! kubectl cluster-info >/dev/null 2>&1; then
      skip "$suite" "no reachable Kubernetes cluster; destructive lifecycle not run"
    else
      check_helm_lifecycle
    fi
  else
    skip "$suite" "release lifecycle requires --allow-destructive"
  fi
}

check_lab6() {
  local suite=lab6
  file_exists monitoring/prometheus.yml "$suite" || true
  file_exists "$ALERTS_FILE" "$suite" || true
  file_exists monitoring/grafana/dashboards/taskflow.json "$suite" || true
  if command -v promtool >/dev/null 2>&1; then
    if promtool check rules "$ALERTS_FILE"; then pass "$suite" "Prometheus rules validate"
    else fail "$suite" "promtool rejected alert rules"; fi
  elif command -v docker >/dev/null 2>&1; then
    local prom_container
    prom_container=$(docker ps --format '{{.Names}}' | grep -E '(^|[-_])prometheus([-_][0-9]+)?$' | head -n 1)
    if [[ -n "$prom_container" ]]; then
      if docker exec "$prom_container" promtool check rules /etc/prometheus/alerts.yml; then
        pass "$suite" "Prometheus rules validate in $prom_container"
      else
        fail "$suite" "promtool rejected alert rules"
      fi
    else
      skip "$suite" "promtool unavailable; alert syntax check skipped"
    fi
  else
    skip "$suite" "promtool unavailable; alert syntax check skipped"
  fi
  local targets_json
  if targets_json=$(curl -fsS --max-time 4 "$PROMETHEUS_URL/api/v1/targets" 2>/dev/null); then
    local up
    up=$(printf '%s' "$targets_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(sum(t.get("health")=="up" for t in d.get("data",{}).get("activeTargets",[])))' 2>/dev/null || echo 0)
    if [[ "$up" -ge 2 ]]; then pass "$suite" "$up Prometheus scrape targets are UP"
    else fail "$suite" "only $up Prometheus targets are UP; need at least 2"; fi
  else
    skip "$suite" "Prometheus is not reachable at $PROMETHEUS_URL"
  fi
  if curl -fsS --max-time 4 "$GRAFANA_URL/api/health" >/dev/null 2>&1; then
    pass "$suite" "Grafana health endpoint responds"
  else
    skip "$suite" "Grafana is not reachable at $GRAFANA_URL"
  fi
  if [[ "$REQUIRE_FIRING_ALERT" == true ]]; then
    local alerts
    if alerts=$(curl -fsS --max-time 4 "$PROMETHEUS_URL/api/v1/alerts" 2>/dev/null); then
      if printf '%s' "$alerts" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if any(a.get("state") in ("firing","pending") for a in d.get("data",{}).get("alerts",[])) else 1)'; then
        pass "$suite" "at least one alert is pending or firing"
      else
        fail "$suite" "REQUIRE_FIRING_ALERT=true but no pending/firing alert was found"
      fi
    else
      fail "$suite" "Prometheus alerts API is unreachable"
    fi
  fi
}

case "$SUITE" in
  lab1) check_lab1 ;;
  lab2) check_lab2 ;;
  lab3) check_lab3 ;;
  lab4) check_lab4 ;;
  lab5) check_lab5 ;;
  lab6) check_lab6 ;;
  all) check_lab1; check_lab2; check_lab3; check_lab4; check_lab5; check_lab6 ;;
  *) printf 'Invalid suite: %s\n' "$SUITE" >&2; usage >&2; exit 2 ;;
esac

if [[ "$STRICT" == true ]]; then
  if grep -Eq '^[[:space:]]*FROM[[:space:]]+(node|nginx)(:latest)?([[:space:]]|$)' backend/Dockerfile frontend/Dockerfile; then
    fail strict "all Dockerfile base images must be version-pinned"
  else
    pass strict "Dockerfile base images are version-pinned"
  fi
  if grep -Eq '(^|/)terraform/\.terraform/|(^|/)\*\.tfstate' .gitignore; then
    pass strict ".gitignore excludes Terraform working state"
  else
    fail strict ".gitignore must exclude Terraform state"
  fi
fi

if [[ -n "$JSON_REPORT" || -n "$JUNIT_REPORT" ]]; then
  python3 - "$JSON_REPORT" "$JUNIT_REPORT" "${RESULTS[@]}" <<'PY'
import json
import os
import sys
import xml.etree.ElementTree as ET

json_path, junit_path, *raw = sys.argv[1:]
results = []
for line in raw:
    status, suite, message = line.split("|", 2)
    results.append({"status": status, "suite": suite, "message": message})
if json_path:
    with open(json_path, "w", encoding="utf-8") as output:
        json.dump({"results": results}, output, indent=2)
        output.write("\n")
if junit_path:
    failures = sum(item["status"] == "FAIL" for item in results)
    skipped = sum(item["status"] == "SKIP" for item in results)
    root = ET.Element("testsuite", name="TaskFlow DevOps verification",
                      tests=str(len(results)), failures=str(failures), skipped=str(skipped))
    for index, item in enumerate(results, 1):
        case = ET.SubElement(root, "testcase", classname=item["suite"], name=f"{item['suite']} check {index}")
        if item["status"] == "FAIL":
            ET.SubElement(case, "failure", message=item["message"])
        elif item["status"] == "SKIP":
            ET.SubElement(case, "skipped", message=item["message"])
    ET.ElementTree(root).write(junit_path, encoding="utf-8", xml_declaration=True)
PY
fi

printf '\nVerification complete: %d failure(s)\n' "$FAILURES"
((FAILURES == 0))
