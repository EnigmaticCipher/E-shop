#!/usr/bin/env bash
#
# End of session: stop ALL billing.
#
#   bash terraform/scripts/session-down.sh
#
# Order matters: Kubernetes LoadBalancer Services are deleted first (the cloud
# provider must release the ELBs before the VPC can go), then the ephemeral
# stack is destroyed (cluster + nodes + add-ons), then the Jenkins instance is
# stopped. Persistent data (ECR, DynamoDB, SNS, state) is kept; Jenkins'
# disk/config survives because the instance is stopped, not deleted.
#
# Restart next session with: bash terraform/scripts/session-up.sh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
say() { printf '\n== %s ==\n' "$*"; }

command -v terraform >/dev/null 2>&1 || die "terraform is not installed."
command -v aws >/dev/null 2>&1 || die "aws CLI is not installed."
command -v kubectl >/dev/null 2>&1 || die "kubectl is not installed."

aws sts get-caller-identity >/dev/null 2>&1 \
  || die "AWS credentials are not valid or have expired. Restart the lab session."

JENKINS_ID="$(terraform -chdir="$ROOT_DIR/persistent" output -raw jenkins_instance_id 2>/dev/null || true)"
[ -n "$JENKINS_ID" ] || die "could not read jenkins_instance_id from persistent outputs."

say "Releasing Kubernetes load balancers"
# Best-effort: the cluster may already be gone on a re-run.
kubectl delete svc --all -n retail --ignore-not-found
helm() { command -v helm >/dev/null 2>&1 && command helm "$@"; }
helm uninstall monitoring -n monitoring --ignore-not-found || true
# Pods must go before PVCs: a PVC stays Terminating while a pod uses it, and
# `kubectl delete pvc` waits for completion by default — deleting PVCs (or a
# bound PV with slow local-path cleanup) deadlock. --wait=false makes the
# deletes fire-and-forget; the cluster destroy removes the rest.
kubectl delete pods --all -n retail --ignore-not-found
kubectl delete pvc --all -n retail --ignore-not-found --wait=false
kubectl delete pvc --all -n monitoring --ignore-not-found --wait=false

say "Waiting 60s for load balancer cleanup"
sleep 60

say "Destroying the ephemeral stack (cluster and nodes)"
bash "$ROOT_DIR/scripts/down.sh" --auto-approve

say "Stopping Jenkins instance $JENKINS_ID"
STATE="$(aws ec2 describe-instances --region "$REGION" --instance-ids "$JENKINS_ID" \
  --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || echo unknown)"
case "$STATE" in
  running|pending)
    aws ec2 stop-instances --region "$REGION" --instance-ids "$JENKINS_ID" >/dev/null
    aws ec2 wait instance-stopped --region "$REGION" --instance-ids "$JENKINS_ID"
    echo "Jenkins stopped."
    ;;
  stopped) echo "Jenkins already stopped." ;;
  *) echo "Jenkins state is '$STATE'; leaving it alone." ;;
esac

say "Verify nothing billable is left (except disks/state)"
echo "Clusters:      $(aws eks list-clusters --region "$REGION" --query 'clusters[]' --output text)"
echo "ELB (classic): $(aws elb describe-load-balancers --region "$REGION" --query 'LoadBalancerDescriptions[].LoadBalancerName' --output text)"
echo "ELB (v2):      $(aws elbv2 describe-load-balancers --region "$REGION" --query 'LoadBalancers[].LoadBalancerName' --output text)"
echo "EIP:           $(aws ec2 describe-addresses --region "$REGION" --query 'Addresses[].PublicIp' --output text)"
echo "Note the remaining lab budget and the time, then end the session."
