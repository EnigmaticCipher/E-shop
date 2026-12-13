# Terraform adaptations for the Learner Lab account

The Terraform stacks were written for a normal AWS account with an
administrator role. The Learner Lab adds three constraints that required a
change. Everything else stayed as planned.

## 1. Pre-created IAM roles have generated names

The lab does not expose `LabEksClusterRole`/`LabEksNodeRole` under those exact
names: it appends a hash, and the control-plane role and node role are two
different principals.

* `ephemeral/variables.tf` gained `node_role_name`.
* `data.tf` looks up `data.aws_iam_role.nodes`.
* `nodes.tf` sets `node_role_arn = data.aws_iam_role.nodes.arn` (it previously
  reused the cluster role, whose trust policy only allows `eks.amazonaws.com`,
  so the node group could never launch).
* Both exact names live in `ephemeral/terraform.tfvars`; `bootstrap.sh`
  discovers them with `iam list-roles` and prints the two lines to paste.

Verify:

```bash
aws iam get-role --role-name "$(terraform -chdir=terraform/ephemeral output -raw node_role_arn | cut -d/ -f2)" \
  --query Role.AssumeRolePolicyDocument
```

## 2. ECR repository policies cannot carry a Resource element

`SetRepositoryPolicy` rejects any policy whose statement includes `Resource`
(the repository is implied by the API call). The first apply failed with
`Invalid repository policy provided`. `persistent/ecr.tf` therefore grants the
push actions to LabRole without a `Resource` key.

## 3. SNS topic policies reject `sns:*`

The lab policy validator answers `Policy statement action out of service scope`
for the wildcard. The owner statement lists the concrete SNS actions instead
(both the SNS console and the GetTopicAttributes path).

## 4. The SCP denies S3 object-lock reads

Error:

```
not authorized to perform: s3:GetBucketObjectLockConfiguration
... with an explicit deny in a service control policy
```

The AWS provider calls `GetObjectLockConfiguration` on **every refresh** of
`aws_s3_bucket` (verified in provider source v5.100 and v6 `main`), so no
`ignore_changes` or flag avoids it. Terraform cannot manage *any* bucket in this
account.

The incident bucket is therefore created by `terraform/scripts/bootstrap.sh`
with the AWS CLI (idempotent): private public-access block, AES256 encryption,
`BucketOwnerEnforced`, and a lifecycle rule that expires `incidents/` after 7
days. Terraform keeps the deterministic name in `persistent/s3.tf`
(`local.incident_bucket`) and passes it to the Lambda. `down.sh --all` deletes
the bucket with the CLI.

This is the only resource outside Terraform state. It is documented here and in
the `bootstrap.sh` header.

## 5. The Lambda handler was missing

`persistent/sns_lambda.tf` archives `lambda/` but the directory only contained
`.gitkeep`, so `CreateFunction` failed with `Uploaded file must be a non-empty
zip`. `lambda/incident_handler.py` now implements the handler: it stores each
alarm as JSON in S3 and DynamoDB and, on `ALARM`, raises the node group desired
size by one up to its maximum. Scaling errors are logged, never raised, so an
incident is always recorded.

## 6. EBS CSI has no IRSA on the lab roles

The add-on installs, but its controller inherits the node role, which lacks EBS
permissions. If `data-catalog-mysql-0` or `data-demo-persistent-0` stays
`Pending`, install Rancher local-path and repoint the two charts:

```bash
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.31/deploy/local-path-storage.yaml
helm upgrade catalog src/catalog/chart -n retail --reuse-values \
  --set mysql.persistentVolume.storageClass=local-path --wait
helm upgrade orders src/orders/chart -n retail --reuse-values \
  --set postgresql.persistentVolume.storageClass=local-path --wait
```

The volume then survives pod deletion but not node replacement. State that
limit in the report.

## 8. Jenkins apt signing key rotated (2026)

The bootstrap failed with `NO_PUBKEY 7198F4B714ABFC68`: Jenkins rotated its
Debian signing key for LTS 2.541.1 (2026-01), and the 2023 key expired
2026-03-26. `set -e` aborted cloud-init, so Jenkins was never installed and
port 8080 refused connections (the GitHub webhook failed with "failed to
connect to host").

`jenkins-user-data.tftpl` now uses `jenkins.io-2026.key` (armored `.asc` in
`/etc/apt/keyrings/`, `signed-by=` entry) and installs `openjdk-21-jre-headless`
plus `fontconfig`, which current Jenkins requires. The running instance was
repaired in place via SSM (`AWS-RunShellScript`); no secret was read.

Note: GitHub also publishes small webhook source ranges `9.234.98.160/28` and
`9.234.106.48/28` which are not in the Jenkins security group yet; the four
main ranges cover normal delivery. Add the `/28`s if a delivery ever fails.

## 7. Monitoring chart pin

`victoria-metrics-k8s-stack` keys change between releases, so
`scripts/shopops/up.sh` pins `VM_CHART_VERSION=0.100.2`. The values were
rendered against that version: Grafana consumes `grafana-admin`
(`admin-user`/`admin-password`), the `ui` Service stays the only external
entry point, and the operator CRDs (including `VMRule`) ship with the chart.
