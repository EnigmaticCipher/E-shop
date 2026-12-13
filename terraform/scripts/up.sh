#!/usr/bin/env bash
#
# Apply the ShopOps Terraform stacks.
#
#   bash terraform/scripts/up.sh                 # interactive plan/apply
#   bash terraform/scripts/up.sh --auto-approve  # CI / unattended
#   bash terraform/scripts/up.sh --kubeconfig    # also configure kubectl
#   bash terraform/scripts/up.sh --only ephemeral
#
# The persistent stack is applied first because the ephemeral stack consumes
# its remote state (VPC, subnets, SNS topic).

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"

AUTO_APPROVE=false
UPDATE_KUBECONFIG=false
ONLY=""

usage() {
  sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
say() { printf '\n== %s ==\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    -y|--auto-approve) AUTO_APPROVE=true ;;
    --kubeconfig) UPDATE_KUBECONFIG=true ;;
    --only)
      shift
      [ $# -gt 0 ] || die "--only needs persistent or ephemeral"
      ONLY="$1"
      ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

case "$ONLY" in
  ""|persistent|ephemeral) ;;
  *) die "--only must be persistent or ephemeral" ;;
esac

command -v terraform >/dev/null 2>&1 || die "terraform is not installed."
command -v aws >/dev/null 2>&1 || die "aws CLI is not installed (use CloudShell)."

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
say "Account $ACCOUNT_ID, region $REGION"

tfvar() {
  local file="$1" name="$2"
  sed -nE "s/^[[:space:]]*${name}[[:space:]]*=[[:space:]]*\"?([^\"]*)\"?[[:space:]]*$/\1/p" \
    "$file" | head -n 1
}

for stack in persistent ephemeral; do
  [ -f "$ROOT_DIR/$stack/backend.hcl" ] \
    || die "$stack/backend.hcl is missing. Run: bash terraform/scripts/bootstrap.sh"
  [ -f "$ROOT_DIR/$stack/terraform.tfvars" ] \
    || die "$stack/terraform.tfvars is missing. Copy the .example file and edit it."
done

PERSISTENT_TFVARS="$ROOT_DIR/persistent/terraform.tfvars"
EPHEMERAL_TFVARS="$ROOT_DIR/ephemeral/terraform.tfvars"

if grep -q '203\.0\.113\.10' "$PERSISTENT_TFVARS" 2>/dev/null; then
  printf 'WARNING: admin_cidrs still contains the documentation placeholder.\n' >&2
  printf '         Jenkins port 8080 will be unreachable until you set your public IP /32.\n' >&2
fi

EKS_ROLE_NAME="$(tfvar "$EPHEMERAL_TFVARS" eks_role_name)"
EKS_ROLE_NAME="${EKS_ROLE_NAME:-LabEksClusterRole}"
NODE_ROLE_NAME="$(tfvar "$EPHEMERAL_TFVARS" node_role_name)"
NODE_ROLE_NAME="${NODE_ROLE_NAME:-LabEksNodeRole}"
EKS_VERSION="$(tfvar "$EPHEMERAL_TFVARS" eks_version)"

if ! aws iam get-role --role-name "$EKS_ROLE_NAME" >/dev/null 2>&1; then
  die "IAM role $EKS_ROLE_NAME does not exist. Set eks_role_name in ephemeral/terraform.tfvars."
fi

if [ "$ONLY" != "persistent" ] && ! aws iam get-role --role-name "$NODE_ROLE_NAME" >/dev/null 2>&1; then
  die "IAM role $NODE_ROLE_NAME does not exist. Set node_role_name in ephemeral/terraform.tfvars."
fi

if [ -n "$EKS_VERSION" ]; then
  if ! aws eks describe-cluster-versions \
    --region "$REGION" \
    --query 'clusterVersions[].clusterVersion' \
    --output text 2>/dev/null \
    | tr '\t' '\n' \
    | grep -qx "$EKS_VERSION"; then
    die "EKS $EKS_VERSION is not offered in $REGION. Update eks_version in ephemeral/terraform.tfvars."
  fi
fi

PERSISTENT_EKS_VERSION="$(tfvar "$PERSISTENT_TFVARS" eks_version)"
if [ -n "$PERSISTENT_EKS_VERSION" ] && [ -n "$EKS_VERSION" ] \
  && [ "$PERSISTENT_EKS_VERSION" != "$EKS_VERSION" ]; then
  printf 'WARNING: persistent eks_version=%s but ephemeral eks_version=%s.\n' \
    "$PERSISTENT_EKS_VERSION" "$EKS_VERSION" >&2
  printf '         Jenkins kubectl will not match the cluster minor version.\n' >&2
fi

apply_stack() {
  local stack="$1"
  local plan="$ROOT_DIR/$stack/shopops.tfplan"

  say "Applying $stack stack"
  terraform -chdir="$ROOT_DIR/$stack" init \
    -input=false \
    -reconfigure \
    -backend-config="$ROOT_DIR/$stack/backend.hcl"

  terraform -chdir="$ROOT_DIR/$stack" plan \
    -input=false \
    -out="$plan"

  if [ "$AUTO_APPROVE" = true ]; then
    terraform -chdir="$ROOT_DIR/$stack" apply -input=false "$plan"
  else
    terraform -chdir="$ROOT_DIR/$stack" apply "$plan"
  fi

  rm -f "$plan"
}

tf_output() {
  local stack="$1" name="$2"
  terraform -chdir="$ROOT_DIR/$stack" output -raw "$name"
}

if [ "$ONLY" != "ephemeral" ]; then
  apply_stack persistent
fi

if [ "$ONLY" != "persistent" ]; then
  apply_stack ephemeral
fi

if [ "$ONLY" != "ephemeral" ]; then
  say "Persistent stack outputs"
  echo "Jenkins URL:      $(tf_output persistent jenkins_url)"
  echo "ECR registry:     $(tf_output persistent ecr_registry)"
  echo "SNS alerts topic: $(tf_output persistent sns_topic_arn)"
  echo "Incident bucket:  $(tf_output persistent incident_bucket)"
fi

if [ "$ONLY" != "persistent" ]; then
  CLUSTER_NAME="$(tf_output ephemeral cluster_name)"

  say "Ephemeral stack outputs"
  echo "EKS cluster:      $CLUSTER_NAME"
  echo "Kubeconfig:       $(tf_output ephemeral kubeconfig_command)"
  echo "Node group:       $(tf_output ephemeral node_group_name)"
  echo "CPU alarm:        $(tf_output ephemeral alarm_name)"

  if [ "$UPDATE_KUBECONFIG" = true ]; then
    say "Configuring kubectl"
    aws eks update-kubeconfig \
      --region "$REGION" \
      --name "$CLUSTER_NAME" \
      --alias "$CLUSTER_NAME"

    if command -v kubectl >/dev/null 2>&1; then
      kubectl get nodes -o wide || true
    else
      echo "kubectl is not installed in this shell; kubeconfig was still updated."
    fi
  fi
fi

say "Done"
echo "Jenkins initial admin password (on the instance):"
echo "  sudo cat /var/lib/jenkins/secrets/initialAdminPassword"
echo "Destroy the EKS stack at the end of the session:"
echo "  bash terraform/scripts/down.sh --auto-approve"
