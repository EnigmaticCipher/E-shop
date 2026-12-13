# The Learner Lab service control policy denies
# s3:GetBucketObjectLockConfiguration on every bucket. The AWS provider calls
# GetObjectLockConfiguration on every refresh of aws_s3_bucket (v5 and v6), so
# Terraform cannot manage a bucket in this account at all.
#
# scripts/bootstrap.sh therefore creates the bucket and its guardrails with the
# AWS CLI, and Terraform only consumes the deterministic name.
locals {
  incident_bucket = "${var.project}-incidents-${data.aws_caller_identity.current.account_id}"
}
