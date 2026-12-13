#!/usr/bin/env bash
#
# ShopOps - deploy the retail store sample application to EKS.
#
# Installs the five Helm releases into `retail`, creates the gp3 StorageClass,
# optionally injects cart AWS credentials for the current lab session, and
# installs the monitoring stack. Safe to re-run: every step is idempotent.
#
# Usage (from anywhere):
#   bash scripts/shopops/up.sh
#
# Environment:
#   CLUSTER_NAME       EKS cluster name           (default eks-shopops)
#   AWS_REGION         AWS region                 (default us-east-1)
#   NAMESPACE          application namespace      (default retail)
#   SKIP_KUBECONFIG=1  do not run aws eks update-kubeconfig
#   INJECT_AWS_CREDS=1 create the carts credential Secret from the current
#                      AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY env vars
#   WITH_MONITORING=0  skip the VictoriaMetrics/Grafana stack
#   GRAFANA_ADMIN_PASSWORD  Grafana admin password; generated and printed once
#                           when unset
#   VM_CHART_VERSION   pin the monitoring chart version (recommended in the lab)
#   LOCAL_PATH_MANIFEST override the local-path provisioner manifest URL
#   HELM / KUBECTL     override the binaries
#
# No secret is written to disk or to Git by this script.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

CLUSTER_NAME="${CLUSTER_NAME:-eks-shopops}"
AWS_REGION="${AWS_REGION:-us-east-1}"
NAMESPACE="${NAMESPACE:-retail}"
HELM="${HELM:-helm}"
KUBECTL="${KUBECTL:-kubectl}"
HELM_TIMEOUT="${HELM_TIMEOUT:-5m}"
WITH_MONITORING="${WITH_MONITORING:-1}"
INJECT_AWS_CREDS="${INJECT_AWS_CREDS:-0}"
VM_CHART_VERSION="${VM_CHART_VERSION:-0.100.2}"

log() { printf '\n==> %s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v "$HELM" >/dev/null 2>&1 || fail "helm not found in PATH"
command -v "$KUBECTL" >/dev/null 2>&1 || fail "kubectl not found in PATH"

if [[ "${SKIP_KUBECONFIG:-0}" != "1" ]]; then
  command -v aws >/dev/null 2>&1 || fail "aws CLI not found (or set SKIP_KUBECONFIG=1)"
  log "Updating kubeconfig for $CLUSTER_NAME in $AWS_REGION"
  aws eks update-kubeconfig --name "$CLUSTER_NAME" --region "$AWS_REGION" >/dev/null
fi

"$KUBECTL" cluster-info >/dev/null || fail "cannot reach the cluster"

log "Namespaces and StorageClasses"
"$KUBECTL" apply -f k8s/namespace.yaml
"$KUBECTL" apply -f k8s/storageclass-gp3.yaml

# The EBS CSI driver cannot get IAM permissions in the Learner Lab (the SCP
# denies iam:AttachRolePolicy), so local-path is the default class. See
# k8s/storageclass-local-path.yaml.
LOCAL_PATH_MANIFEST="${LOCAL_PATH_MANIFEST:-https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.31/deploy/local-path-storage.yaml}"
if ! "$KUBECTL" get storageclass local-path >/dev/null 2>&1; then
  log "Installing the local-path provisioner"
  "$KUBECTL" apply -f "$LOCAL_PATH_MANIFEST"
fi
"$KUBECTL" apply -f k8s/storageclass-local-path.yaml
"$KUBECTL" rollout status deployment/local-path-provisioner -n local-path-storage --timeout=3m

install_release() {
  local release="$1" chart="$2" values="$3"
  log "Helm release: $release"
  "$HELM" upgrade --install "$release" "$chart" \
    --namespace "$NAMESPACE" \
    --values "$values" \
    --wait --timeout "$HELM_TIMEOUT"
}

# Dependency order: databases first, then the services that call them, then ui.
install_release catalog  src/catalog/chart  k8s/values/catalog.yaml
install_release carts    src/cart/chart     k8s/values/cart.yaml
install_release orders   src/orders/chart   k8s/values/orders.yaml
install_release checkout src/checkout/chart k8s/values/checkout.yaml
install_release ui       src/ui/chart       k8s/values/ui.yaml

if [[ "$INJECT_AWS_CREDS" == "1" ]]; then
  log "Injecting the current AWS session credentials into the carts Deployment"
  [[ -n "${AWS_ACCESS_KEY_ID:-}" ]] || fail "INJECT_AWS_CREDS=1 but AWS_ACCESS_KEY_ID is empty"
  [[ -n "${AWS_SECRET_ACCESS_KEY:-}" ]] || fail "INJECT_AWS_CREDS=1 but AWS_SECRET_ACCESS_KEY is empty"

  secret_args=(
    "--from-literal=AWS_ACCESS_KEY_ID=${AWS_ACCESS_KEY_ID}"
    "--from-literal=AWS_SECRET_ACCESS_KEY=${AWS_SECRET_ACCESS_KEY}"
    "--from-literal=AWS_REGION=${AWS_REGION}"
  )
  if [[ -n "${AWS_SESSION_TOKEN:-}" ]]; then
    secret_args+=("--from-literal=AWS_SESSION_TOKEN=${AWS_SESSION_TOKEN}")
  fi

  "$KUBECTL" create secret generic carts-aws \
    --namespace "$NAMESPACE" \
    "${secret_args[@]}" \
    --dry-run=client -o yaml | "$KUBECTL" apply -f -

  "$KUBECTL" set env "deployment/carts" --namespace "$NAMESPACE" --from=secret/carts-aws
  "$KUBECTL" rollout status "deployment/carts" --namespace "$NAMESPACE" --timeout="$HELM_TIMEOUT"
fi

if [[ "$WITH_MONITORING" == "1" ]]; then
  log "Monitoring stack"
  "$KUBECTL" create namespace monitoring --dry-run=client -o yaml | "$KUBECTL" apply -f -

  grafana_password="${GRAFANA_ADMIN_PASSWORD:-}"
  generated=0
  if [[ -z "$grafana_password" ]]; then
    grafana_password="$(head -c 32 /dev/urandom | base64 | tr -d '\n=+/' | cut -c1-24)"
    generated=1
  fi

  "$KUBECTL" create secret generic grafana-admin \
    --namespace monitoring \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$grafana_password" \
    --dry-run=client -o yaml | "$KUBECTL" apply -f -

  if ! "$HELM" repo list -o name 2>/dev/null | grep -qx 'vm'; then
    "$HELM" repo add vm https://victoriametrics.github.io/helm-charts/
  fi
  "$HELM" repo update vm >/dev/null

  monitoring_args=(--values k8s/monitoring-values.yaml)
  if [[ -n "$VM_CHART_VERSION" ]]; then
    monitoring_args+=("--version" "$VM_CHART_VERSION")
  fi
  if "$HELM" upgrade --install monitoring vm/victoria-metrics-k8s-stack \
      --namespace monitoring "${monitoring_args[@]}" --wait --timeout 10m; then
    "$KUBECTL" apply -f k8s/vmrule-crashloop.yaml
  else
    printf 'WARNING: monitoring install failed; the application is unaffected.\n' >&2
  fi

  if [[ "$generated" == "1" ]]; then
    printf '\nGrafana admin user: admin\nGrafana admin password (generated, shown once): %s\n' "$grafana_password"
  fi
fi

log "Deployments, Services, HPAs and claims"
"$KUBECTL" get deploy,svc,hpa,pvc --namespace "$NAMESPACE"

log "ui Service"
"$KUBECTL" get svc ui --namespace "$NAMESPACE"

host=""
for _ in $(seq 1 20); do
  host="$("$KUBECTL" get svc ui --namespace "$NAMESPACE" \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
  [[ -n "$host" ]] && break
  sleep 6
done

if [[ -n "$host" ]]; then
  printf '\nUI endpoint: http://%s\n' "$host"
else
  printf '\nThe load balancer hostname is not ready yet. Check with:\n'
  printf '  kubectl get svc ui -n %s\n' "$NAMESPACE"
  printf 'Fallback while it is pending:\n'
  printf '  kubectl port-forward -n %s svc/ui 8080:80\n' "$NAMESPACE"
fi

log "Done"
