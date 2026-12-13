#!/usr/bin/env bash
#
# Destroy the ShopOps Terraform stacks.
#
#   bash terraform/scripts/down.sh                 # destroy EKS (recommended)
#   bash terraform/scripts/down.sh --all           # also destroy persistent
#   bash terraform/scripts/down.sh --auto-approve  # CI / unattended
#
# The default destroys only the ephemeral stack: EKS control plane, workers,
# add-ons, and the CPU alarm. Jenkins, ECR, DynamoDB, S3, and SNS survive
# across lab sessions.
#
# --all also deletes Jenkins, the Elastic IP, ECR repositories and images,
# the DynamoDB tables, the incident S3 bucket, and the SNS topic. The
# Terraform state bucket and lock table created by bootstrap.sh are kept.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"

DESTROY_ALL=false
AUTO_APPROVE=false

usage() {
  sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
say() { printf '\n== %s ==\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --all) DESTROY_ALL=true ;;
    -y|--auto-approve) AUTO_APPROVE=true ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

command -v terraform >/dev/null 2>&1 || die "terraform is not installed."
command -v aws >/dev/null 2>&1 || die "aws CLI is not installed (use CloudShell)."

aws sts get-caller-identity >/dev/null 2>&1 \
  || die "AWS credentials are not valid or have expired. Restart the lab session."

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

if [ "$DESTROY_ALL" = true ]; then
  cat <<'EOF'
WARNING: --all destroys the persistent stack as well:
  - Jenkins EC2 instance and Elastic IP
  - ECR repositories and all images
  - DynamoDB carts and incidents tables
  - S3 incident bucket
  - SNS alerts topic
EOF
fi

destroy_stack() {
  local stack="$1"

  [ -f "$ROOT_DIR/$stack/backend.hcl" ] \
    || die "$stack/backend.hcl is missing. Run: bash terraform/scripts/bootstrap.sh"

  say "Destroying $stack stack"
  terraform -chdir="$ROOT_DIR/$stack" init \
    -input=false \
    -reconfigure \
    -backend-config="$ROOT_DIR/$stack/backend.hcl"

  if [ "$AUTO_APPROVE" = true ]; then
    terraform -chdir="$ROOT_DIR/$stack" destroy -input=false -auto-approve
  else
    terraform -chdir="$ROOT_DIR/$stack" destroy -input=false
  fi
}

say "Pre-destroy check for Kubernetes load balancers"
LEFTOVER_LBS="$(aws elbv2 describe-load-balancers \
  --region "$REGION" \
  --query "LoadBalancers[?contains(LoadBalancerName, 'k8s')].LoadBalancerName" \
  --output text 2>/dev/null || true)"

if [ -n "${LEFTOVER_LBS//[[:space:]]/}" ]; then
  printf 'WARNING: these Kubernetes load balancers still exist:\n%s\n' "$LEFTOVER_LBS" >&2
  printf '         Delete their Services before --all, or the VPC destroy will fail.\n' >&2
fi

destroy_stack ephemeral

if [ "$DESTROY_ALL" = true ]; then
  destroy_stack persistent
  say "Persistent stack destroyed"

  # The incident bucket is created by bootstrap.sh, not Terraform, so remove it
  # here (see persistent/s3.tf for why).
  BUCKET="${PROJECT:-shopops}-incidents-${ACCOUNT_ID}"
  aws s3 rm "s3://$BUCKET" --recursive >/dev/null 2>&1 || true
  aws s3api delete-bucket --bucket "$BUCKET" --region "$REGION" >/dev/null 2>&1 || true
  echo "Removed incident bucket $BUCKET (if it existed)."

  echo "The Terraform state bucket and lock table were intentionally kept."
else
  say "Ephemeral stack destroyed"
  echo "Persistent resources (Jenkins, ECR, DynamoDB, S3, SNS) were kept."
  echo "Use --all to remove them as well."
fi

echo "Run: bash terraform/scripts/verify-clean.sh"
