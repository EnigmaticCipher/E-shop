#!/usr/bin/env bash
#
# One-time ShopOps Terraform setup.
#
# Run this from AWS CloudShell (or any shell with lab credentials):
#   bash terraform/scripts/bootstrap.sh
#
# It creates the S3 state bucket and DynamoDB lock table, writes backend.hcl
# for both stacks, scaffolds terraform.tfvars, and checks the pre-created
# Learner Lab roles and EKS versions. It does not create any IAM resources.

set -euo pipefail

REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"
PROJECT="${PROJECT:-shopops}"
EKS_ROLE_NAME="${EKS_ROLE_NAME:-}"
NODE_ROLE_NAME="${NODE_ROLE_NAME:-}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

say() { printf '\n== %s ==\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
fail() { printf 'ERROR: %s\n' "$*" >&2; }

if ! command -v aws >/dev/null 2>&1; then
  echo "The AWS CLI is required. Run this script in AWS CloudShell." >&2
  exit 1
fi

if [ "$REGION" != "us-east-1" ]; then
  warn "The Learner Lab is pinned to us-east-1; current region is $REGION."
fi

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
CALLER_ARN="$(aws sts get-caller-identity --query Arn --output text)"
say "Account $ACCOUNT_ID ($CALLER_ARN), region $REGION"

BUCKET="${PROJECT}-tfstate-${ACCOUNT_ID}"
LOCK_TABLE="${PROJECT}-tflock"

# ---------------------------------------------------------------------------
# S3 state bucket
# ---------------------------------------------------------------------------
say "S3 state bucket: $BUCKET"

if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  echo "Already exists."
else
  if [ "$REGION" = "us-east-1" ]; then
    aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" >/dev/null
  else
    aws s3api create-bucket \
      --bucket "$BUCKET" \
      --region "$REGION" \
      --create-bucket-configuration "LocationConstraint=$REGION" >/dev/null
  fi

  aws s3api put-bucket-versioning \
    --bucket "$BUCKET" \
    --versioning-configuration Status=Enabled

  aws s3api put-bucket-encryption \
    --bucket "$BUCKET" \
    --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

  aws s3api put-public-access-block \
    --bucket "$BUCKET" \
    --public-access-block-configuration \
    'BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true'

  echo "Created with versioning, AES256 encryption, and public access blocked."
fi

# ---------------------------------------------------------------------------
# DynamoDB state lock table
# ---------------------------------------------------------------------------
say "DynamoDB lock table: $LOCK_TABLE"

if aws dynamodb describe-table --table-name "$LOCK_TABLE" >/dev/null 2>&1; then
  echo "Already exists."
else
  aws dynamodb create-table \
    --table-name "$LOCK_TABLE" \
    --attribute-definitions AttributeName=LockID,AttributeType=S \
    --key-schema AttributeName=LockID,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST >/dev/null

  aws dynamodb wait table-exists --table-name "$LOCK_TABLE"
  echo "Created."
fi

# ---------------------------------------------------------------------------
# Backend config for both stacks
# ---------------------------------------------------------------------------
write_backend() {
  local stack="$1"
  local key="$2"

  cat > "$ROOT_DIR/$stack/backend.hcl" <<EOF
bucket         = "$BUCKET"
key            = "$key"
region         = "$REGION"
dynamodb_table = "$LOCK_TABLE"
encrypt        = true
EOF

  echo "Wrote $stack/backend.hcl"
}

say "Backend configuration"
write_backend persistent "persistent/terraform.tfstate"
write_backend ephemeral "ephemeral/terraform.tfstate"

# ---------------------------------------------------------------------------
# tfvars scaffolding
# ---------------------------------------------------------------------------
say "Variable files"

for stack in persistent ephemeral; do
  if [ -f "$ROOT_DIR/$stack/terraform.tfvars" ]; then
    echo "$stack/terraform.tfvars already exists; leaving it alone."
  else
    cp "$ROOT_DIR/$stack/terraform.tfvars.example" "$ROOT_DIR/$stack/terraform.tfvars"
    echo "Created $stack/terraform.tfvars from the example."
  fi
done

# Fill the state bucket in the generated ephemeral tfvars when it still has
# the placeholder account ID.
EPHEMERAL_TFVARS="$ROOT_DIR/ephemeral/terraform.tfvars"
if grep -qE '^persistent_state_bucket.*123456789012' "$EPHEMERAL_TFVARS"; then
  sed -i.bak \
    "s|^persistent_state_bucket.*|persistent_state_bucket = \"$BUCKET\"|" \
    "$EPHEMERAL_TFVARS"
  rm -f "$EPHEMERAL_TFVARS.bak"
  echo "Set persistent_state_bucket = $BUCKET in ephemeral/terraform.tfvars."
fi

if grep -q '203\.0\.113\.10' "$ROOT_DIR/persistent/terraform.tfvars" 2>/dev/null; then
  warn "Edit terraform/persistent/terraform.tfvars and set admin_cidrs to your public IP /32."
  warn "Jenkins will not be reachable until that value is correct."
fi

# ---------------------------------------------------------------------------
# Incident bucket
# ---------------------------------------------------------------------------
# The lab SCP denies s3:GetBucketObjectLockConfiguration, which the AWS provider
# always calls when it refreshes aws_s3_bucket. The bucket is therefore created
# here, not in Terraform (see persistent/s3.tf).
INCIDENT_BUCKET="${PROJECT}-incidents-${ACCOUNT_ID}"
INCIDENT_EXPIRATION_DAYS="${INCIDENT_BUCKET_EXPIRATION_DAYS:-7}"

say "Incident bucket: $INCIDENT_BUCKET"

if aws s3api head-bucket --bucket "$INCIDENT_BUCKET" >/dev/null 2>&1; then
  echo "Bucket already exists."
else
  aws s3api create-bucket --bucket "$INCIDENT_BUCKET" --region "$REGION" >/dev/null
  echo "Created."
fi

aws s3api put-public-access-block \
  --bucket "$INCIDENT_BUCKET" \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

aws s3api put-bucket-encryption \
  --bucket "$INCIDENT_BUCKET" \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

aws s3api put-bucket-ownership-controls \
  --bucket "$INCIDENT_BUCKET" \
  --ownership-controls '{"Rules":[{"ObjectOwnership":"BucketOwnerEnforced"}]}'

aws s3api put-bucket-lifecycle-configuration \
  --bucket "$INCIDENT_BUCKET" \
  --lifecycle-configuration \
  "{\"Rules\":[{\"ID\":\"expire-incident-json\",\"Status\":\"Enabled\",\"Filter\":{\"Prefix\":\"incidents/\"},\"Expiration\":{\"Days\":${INCIDENT_EXPIRATION_DAYS}}}]}"

echo "Guardrails applied (private, AES256, expire incidents/ after ${INCIDENT_EXPIRATION_DAYS} days)."

# ---------------------------------------------------------------------------
# Pre-created Learner Lab resources
# ---------------------------------------------------------------------------
problems=0

check_role() {
  local role="$1"

  if aws iam get-role --role-name "$role" >/dev/null 2>&1; then
    echo "OK      role $role"
  else
    fail "role $role was not found."
    problems=$((problems + 1))
  fi
}

say "Pre-created IAM resources"
check_role "LabRole"

# Learner Lab names the EKS roles with a random prefix/suffix, so discover them
# by their stable middle part when the environment does not pin them.
discover_role() {
  aws iam list-roles \
    --query "Roles[?contains(RoleName, '$1')].RoleName" \
    --output text 2>/dev/null | tr '\t' '\n' | head -n 1
}

[ -n "$EKS_ROLE_NAME" ] || EKS_ROLE_NAME="$(discover_role 'LabEksClusterRole')"
[ -n "$NODE_ROLE_NAME" ] || NODE_ROLE_NAME="$(discover_role 'LabEksNodeRole')"

if [ -n "$EKS_ROLE_NAME" ]; then
  check_role "$EKS_ROLE_NAME"
else
  fail "no role matching LabEksClusterRole exists."
  problems=$((problems + 1))
fi

if [ -n "$NODE_ROLE_NAME" ]; then
  check_role "$NODE_ROLE_NAME"
else
  fail "no role matching LabEksNodeRole exists."
  problems=$((problems + 1))
fi

echo "Set these in ephemeral/terraform.tfvars:"
echo "  eks_role_name  = \"$EKS_ROLE_NAME\""
echo "  node_role_name = \"$NODE_ROLE_NAME\""

if aws iam get-instance-profile --instance-profile-name LabInstanceProfile >/dev/null 2>&1; then
  echo "OK      instance profile LabInstanceProfile"
else
  fail "instance profile LabInstanceProfile was not found."
  problems=$((problems + 1))
fi

if aws ec2 describe-key-pairs --region "$REGION" --key-names vockey >/dev/null 2>&1; then
  echo "OK      key pair vockey"
else
  warn "key pair vockey was not found; set jenkins_key_name in persistent/terraform.tfvars."
fi

if [ "$problems" -gt 0 ]; then
  warn "Available Lab roles (look for the EKS role and set eks_role_name):"
  aws iam list-roles \
    --query "Roles[?contains(RoleName, 'Lab')].RoleName" \
    --output table || true
fi

# ---------------------------------------------------------------------------
# EKS versions
# ---------------------------------------------------------------------------
say "EKS versions currently offered in $REGION"
aws eks describe-cluster-versions \
  --region "$REGION" \
  --query 'clusterVersions[].clusterVersion' \
  --output text 2>/dev/null \
  | tr '\t' '\n' \
  | sort -rV \
  | head -n 5 \
  || warn "Could not list EKS versions. Check lab permissions."

EKS_VERSION="$(sed -nE 's/^[[:space:]]*eks_version[[:space:]]*=[[:space:]]*"?([0-9.]+)"?.*/\1/p' "$EPHEMERAL_TFVARS" | head -n 1)"
if [ -n "$EKS_VERSION" ]; then
  if aws eks describe-cluster-versions \
    --region "$REGION" \
    --query 'clusterVersions[].clusterVersion' \
    --output text 2>/dev/null \
    | tr '\t' '\n' \
    | grep -qx "$EKS_VERSION"; then
    echo "OK      eks_version $EKS_VERSION is available"
  else
    fail "eks_version $EKS_VERSION is not available in $REGION."
    problems=$((problems + 1))
  fi
fi

say "Bootstrap summary"
if [ "$problems" -gt 0 ]; then
  echo "$problems preflight problem(s) must be fixed before terraform apply."
  exit 1
fi

echo "Backend is ready. Next:"
echo "  1. Edit terraform/persistent/terraform.tfvars (admin_cidrs)."
echo "  2. Review terraform/ephemeral/terraform.tfvars (eks_version, roles)."
echo "  3. Run: bash terraform/scripts/up.sh --auto-approve"
