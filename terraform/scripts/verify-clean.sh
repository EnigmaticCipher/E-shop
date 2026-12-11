#!/usr/bin/env bash
#
# Verify that no billable ShopOps resources were left behind.
#
#   bash terraform/scripts/verify-clean.sh          # ephemeral/EKS only
#   bash terraform/scripts/verify-clean.sh --all    # also require persistent gone
#
# Run after down.sh. Exit code 0 means clean; 1 means leftovers were found.
# Requires AWS credentials and the AWS CLI.

set -uo pipefail

REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}"
PROJECT="${PROJECT:-shopops}"
CLUSTER_NAME="${CLUSTER_NAME:-eks-shopops}"

CHECK_PERSISTENT=false
PROBLEMS=0

for arg in "$@"; do
  case "$arg" in
    --all) CHECK_PERSISTENT=true ;;
    -h|--help)
      sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

if ! command -v aws >/dev/null 2>&1; then
  echo "The AWS CLI is required. Run this script in AWS CloudShell." >&2
  exit 2
fi

if ! aws sts get-caller-identity >/dev/null 2>&1; then
  echo "AWS credentials are not valid or have expired." >&2
  exit 2
fi

section() { printf '\n== %s ==\n' "$*"; }
none() { echo "  none"; }
leftover() {
  PROBLEMS=$((PROBLEMS + 1))
  printf '  LEFTOVER: %s\n' "$*"
}
has_value() { [ -n "${1//[[:space:]]/}" ]; }

# ---------------------------------------------------------------------------
# Ephemeral / EKS resources
# ---------------------------------------------------------------------------
section "EKS clusters in $REGION"
CLUSTERS="$(aws eks list-clusters \
  --region "$REGION" \
  --query 'clusters[]' \
  --output text 2>/dev/null || true)"
if has_value "$CLUSTERS"; then
  for cluster in $CLUSTERS; do
    leftover "EKS cluster $cluster (control plane is billable)"
  done
else
  none
fi

section "Worker EC2 instances for cluster $CLUSTER_NAME"
WORKERS="$(aws ec2 describe-instances \
  --region "$REGION" \
  --filters \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    "Name=tag-key,Values=kubernetes.io/cluster/$CLUSTER_NAME" \
  --query 'Reservations[].Instances[].[InstanceId,InstanceType]' \
  --output text 2>/dev/null || true)"
if has_value "$WORKERS"; then
  while IFS=$'\t' read -r instance_id instance_type; do
    [ -n "$instance_id" ] && leftover "EC2 $instance_id ($instance_type)"
  done <<< "$WORKERS"
else
  none
fi

section "Load balancers"
LOAD_BALANCERS="$(aws elbv2 describe-load-balancers \
  --region "$REGION" \
  --query 'LoadBalancers[].[LoadBalancerName,Type]' \
  --output text 2>/dev/null || true)"
CLASSIC_LBS="$(aws elb describe-load-balancers \
  --region "$REGION" \
  --query 'LoadBalancerDescriptions[].LoadBalancerName' \
  --output text 2>/dev/null || true)"
if has_value "$LOAD_BALANCERS"; then
  while IFS=$'\t' read -r name type; do
    [ -n "$name" ] && leftover "load balancer $name ($type)"
  done <<< "$LOAD_BALANCERS"
fi
if has_value "$CLASSIC_LBS"; then
  for name in $CLASSIC_LBS; do
    leftover "classic load balancer $name"
  done
fi
if ! has_value "$LOAD_BALANCERS" && ! has_value "$CLASSIC_LBS"; then
  none
fi

section "Unattached EBS volumes for cluster $CLUSTER_NAME"
VOLUMES="$(aws ec2 describe-volumes \
  --region "$REGION" \
  --filters \
    "Name=status,Values=available" \
    "Name=tag-key,Values=kubernetes.io/cluster/$CLUSTER_NAME" \
  --query 'Volumes[].[VolumeId,Size]' \
  --output text 2>/dev/null || true)"
if has_value "$VOLUMES"; then
  while IFS=$'\t' read -r volume_id size; do
    [ -n "$volume_id" ] && leftover "EBS $volume_id (${size} GiB)"
  done <<< "$VOLUMES"
else
  none
fi

section "NAT gateways tagged Project=$PROJECT"
NATS="$(aws ec2 describe-nat-gateways \
  --region "$REGION" \
  --filters \
    "Name=state,Values=pending,available" \
    "Name=tag:Project,Values=$PROJECT" \
  --query 'NatGateways[].[NatGatewayId,State]' \
  --output text 2>/dev/null || true)"
if has_value "$NATS"; then
  while IFS=$'\t' read -r nat_id state; do
    [ -n "$nat_id" ] && leftover "NAT gateway $nat_id ($state)"
  done <<< "$NATS"
else
  none
fi

section "CloudWatch alarm ${PROJECT}-node-cpu-high"
ALARMS="$(aws cloudwatch describe-alarms \
  --region "$REGION" \
  --alarm-name-prefix "${PROJECT}-node-cpu" \
  --query 'MetricAlarms[].AlarmName' \
  --output text 2>/dev/null || true)"
if has_value "$ALARMS"; then
  for alarm in $ALARMS; do
    leftover "alarm $alarm"
  done
else
  none
fi

# ---------------------------------------------------------------------------
# Persistent resources (optional strict check)
# ---------------------------------------------------------------------------
if [ "$CHECK_PERSISTENT" = true ]; then
  section "Persistent: Jenkins EC2 and Elastic IP"
  JENKINS="$(aws ec2 describe-instances \
    --region "$REGION" \
    --filters \
      "Name=instance-state-name,Values=pending,running,stopping,stopped" \
      "Name=tag:Name,Values=${PROJECT}-jenkins" \
    --query 'Reservations[].Instances[].InstanceId' \
    --output text 2>/dev/null || true)"
  EIPS="$(aws ec2 describe-addresses \
    --region "$REGION" \
    --filters "Name=tag:Project,Values=$PROJECT" \
    --query 'Addresses[].AllocationId' \
    --output text 2>/dev/null || true)"
  if has_value "$JENKINS"; then
    for instance_id in $JENKINS; do
      leftover "Jenkins EC2 $instance_id"
    done
  else
    none
  fi
  if has_value "$EIPS"; then
    for allocation_id in $EIPS; do
      leftover "Elastic IP $allocation_id"
    done
  else
    none
  fi

  section "Persistent: ECR repositories"
  REPOS="$(aws ecr describe-repositories \
    --region "$REGION" \
    --query "repositories[?starts_with(repositoryName, 'retail-')].repositoryName" \
    --output text 2>/dev/null || true)"
  if has_value "$REPOS"; then
    for repo in $REPOS; do
      leftover "ECR repository $repo"
    done
  else
    none
  fi

  section "Persistent: DynamoDB tables"
  TABLES="$(aws dynamodb list-tables \
    --region "$REGION" \
    --query "TableNames[?starts_with(@, '${PROJECT}-')]" \
    --output text 2>/dev/null || true)"
  if has_value "$TABLES"; then
    for table in $TABLES; do
      leftover "DynamoDB table $table"
    done
  else
    none
  fi

  section "Persistent: incident bucket"
  BUCKETS="$(aws s3api list-buckets \
    --query "Buckets[?starts_with(Name, '${PROJECT}-incidents-')].Name" \
    --output text 2>/dev/null || true)"
  if has_value "$BUCKETS"; then
    for bucket in $BUCKETS; do
      leftover "S3 bucket $bucket"
    done
  else
    none
  fi

  section "Persistent: SNS topic and Lambda"
  TOPICS="$(aws sns list-topics \
    --region "$REGION" \
    --query "Topics[?contains(TopicArn, ':${PROJECT}-alerts')].TopicArn" \
    --output text 2>/dev/null || true)"
  FUNCTIONS="$(aws lambda list-functions \
    --region "$REGION" \
    --query "Functions[?FunctionName=='${PROJECT}-incident-handler'].FunctionName" \
    --output text 2>/dev/null || true)"
  if has_value "$TOPICS"; then
    for topic in $TOPICS; do
      leftover "SNS topic $topic"
    done
  else
    echo "  SNS: none"
  fi
  if has_value "$FUNCTIONS"; then
    for function_name in $FUNCTIONS; do
      leftover "Lambda $function_name"
    done
  else
    echo "  Lambda: none"
  fi

  section "Persistent: VPC"
  VPCS="$(aws ec2 describe-vpcs \
    --region "$REGION" \
    --filters "Name=tag:Name,Values=${PROJECT}-vpc" \
    --query 'Vpcs[].VpcId' \
    --output text 2>/dev/null || true)"
  if has_value "$VPCS"; then
    for vpc_id in $VPCS; do
      leftover "VPC $vpc_id"
    done
  else
    none
  fi
else
  section "Persistent resources"
  echo "  Not checked (pass --all after down.sh --all)."
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if [ "$PROBLEMS" -gt 0 ]; then
  printf '\nFAIL: %d leftover resource(s) found in %s.\n' "$PROBLEMS" "$REGION"
  echo "Delete them in the console or with the AWS CLI before ending the session."
  exit 1
fi

printf '\nOK: no leftovers found in %s.\n' "$REGION"
