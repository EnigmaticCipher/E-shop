#!/usr/bin/env bash
#
# Start of session: bring everything back.
#
#   bash terraform/scripts/session-up.sh
#
# 1. Starts the (stopped) Jenkins instance — its disk, jobs and Elastic IP
#    survive a stop, so the webhook URL never changes.
# 2. Applies Terraform (persistent is a no-op if unchanged; ephemeral
#    recreates the cluster and node group) and refreshes kubeconfig.
# 3. Redeploys the application + monitoring with Helm.
#
# Afterwards, if carts crash-loops on DynamoDB credentials (lab session
# tokens expire), re-run the injection block documented in docs/report.md §8:
# load AWS_* env vars from ~/.aws/credentials yourself, create the carts-aws
# Secret, and `kubectl set env deployment/carts -n retail --from=secret/carts-aws`.
# Nothing persistent is lost: DynamoDB carts/incidents, ECR images, SNS/Lambda
# and Jenkins all live in the persistent stack or on Jenkins' own disk.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ESHOP_DIR="$(cd "$ROOT_DIR/.." && pwd)"
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
say() { printf '\n== %s ==\n' "$*"; }

command -v terraform >/dev/null 2>&1 || die "terraform is not installed."
command -v aws >/dev/null 2>&1 || die "aws CLI is not installed."

aws sts get-caller-identity >/dev/null 2>&1 \
  || die "AWS credentials are not valid or have expired. Restart the lab session."

JENKINS_ID="$(terraform -chdir="$ROOT_DIR/persistent" output -raw jenkins_instance_id 2>/dev/null || true)"
[ -n "$JENKINS_ID" ] || die "could not read jenkins_instance_id from persistent outputs."

say "Starting Jenkins instance $JENKINS_ID (if stopped)"
STATE="$(aws ec2 describe-instances --region "$REGION" --instance-ids "$JENKINS_ID" \
  --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || echo unknown)"
case "$STATE" in
  stopped)
    aws ec2 start-instances --region "$REGION" --instance-ids "$JENKINS_ID" >/dev/null
    aws ec2 wait instance-running --region "$REGION" --instance-ids "$JENKINS_ID"
    echo "Jenkins started; waiting for SSH/HTTP readiness..."
    ;;
  running|pending) echo "Jenkins already $STATE." ;;
  *) echo "Jenkins state is '$STATE'; continuing anyway." ;;
esac

say "Terraform: persistent (no-op if unchanged) + ephemeral cluster"
bash "$ROOT_DIR/scripts/up.sh" --auto-approve --kubeconfig

say "Application + monitoring (Helm)"
bash "$ESHOP_DIR/scripts/shopops/up.sh"

say "Done"
echo "Check: kubectl get pods -n retail && kubectl get pods -n monitoring"
echo "Reminder: if carts is CrashLoopBackOff on DynamoDB credentials, re-inject"
echo "the carts-aws Secret from your current lab session (see docs/report.md §8)."
