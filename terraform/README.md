# ShopOps Terraform

Terraform for the ShopOps mini-project. The repository deploys the retail-store
sample on Amazon EKS, with Jenkins, ECR, DynamoDB, S3, and SNS as supporting
services. It is written for the AWS Academy Learner Lab and creates **no IAM
roles**; all roles are pre-created by the lab.

The configuration is split into two stacks:

| Stack | Path | Lifetime | Purpose |
| --- | --- | --- | --- |
| Persistent | `terraform/persistent` | Across lab sessions | VPC, Jenkins, ECR, DynamoDB, S3, SNS, Lambda |
| Ephemeral | `terraform/ephemeral` | Destroyed every session | EKS control plane, workers, add-ons, CPU alarm |

The ephemeral stack consumes the persistent stack through
`terraform_remote_state`, so the persistent stack must be applied first.

## Architecture

```text
                    Internet
                       │
             ┌─────────┴──────────┐
             │                    │
      Jenkins EC2 (EIP)      EKS API endpoint
      LabInstanceProfile      (public, API_AND_CONFIG_MAP)
      → LabRole                    │
             │                     ├── shopops-workers: 2 × t3.medium
             │                     │   LabEksClusterRole, public subnets
             │                     └── add-ons: vpc-cni, EBS CSI, metrics-server
             │
             ├── docker push ──► ECR (repository policy allows LabRole)
             └── kubectl ─────► EKS (access entry: ClusterAdmin)

CloudWatch alarm (worker CPU) ──► SNS shopops-alerts ──► Lambda
                                                          ├── DynamoDB shopops-incidents
                                                          └── S3 shopops-incidents-<account>

Cart pods ──► DynamoDB shopops-carts (id + idx_global_customerId)
```

## Learner Lab constraints encoded here

- Region is pinned to `us-east-1`.
- EKS control plane and workers use the pre-created `LabEksClusterRole`.
- Jenkins and Lambda use the pre-created `LabRole` (`LabInstanceProfile` for
  the EC2 instance).
- No IAM roles, policies, or instance profiles are created. The only IAM-adjacent
  resources are an ECR repository policy and EKS access entries.
- Workers are On-Demand `t3.medium`, desired 2, minimum 2, maximum 3.
- No NAT gateway: the VPC has two public subnets, and workers receive public IPs.
- EKS endpoint is public-only to keep the lab networking simple.
- The ephemeral stack is destroyed at the end of every session.

## Layout

```text
terraform/
├── persistent/
│   ├── versions.tf, providers.tf, variables.tf, data.tf
│   ├── network.tf       VPC, 2 public subnets, IGW, route table
│   ├── ecr.tf           5 repositories, scan on push, LabRole push policy
│   ├── dynamodb.tf      carts table + GSI, incidents table
│   ├── s3.tf            incident bucket, encryption, public-access block, 7-day expiry
│   ├── sns_lambda.tf    alerts topic, Lambda, log group, subscription
│   ├── jenkins.tf       EC2, Elastic IP, security group
│   ├── templates/jenkins-user-data.tftpl
│   ├── outputs.tf       contracts consumed by the ephemeral stack
│   ├── backend.hcl.example, terraform.tfvars.example
│   └── ...
├── ephemeral/
│   ├── eks.tf           EKS cluster
│   ├── access.tf        Jenkins access entry + ClusterAdmin policy
│   ├── addons.tf        vpc-cni, aws-ebs-csi-driver, metrics-server
│   ├── nodes.tf         managed node group + launch template
│   ├── alarm.tf         worker CPU alarm → persistent SNS topic
│   ├── outputs.tf
│   ├── backend.hcl.example, terraform.tfvars.example
│   └── ...
└── scripts/
    ├── bootstrap.sh     state bucket, lock table, backend.hcl, preflight
    ├── up.sh            apply persistent then ephemeral
    ├── down.sh          destroy ephemeral (or everything with --all)
    └── verify-clean.sh  check for leftover billable resources
```

## Prerequisites

- An active AWS Academy Learner Lab session.
- AWS CloudShell (recommended) or a shell with the lab credentials exported.
- Terraform 1.6 or newer.
- AWS CLI v2.
- `kubectl` is optional but useful for the smoke test.

The scripts assume `terraform` and `aws` are on `PATH`. In CloudShell, upload or
clone the repository, then `cd` into it.

## Quick start

### 1. Bootstrap the remote state (once per account)

```bash
bash terraform/scripts/bootstrap.sh
```

This creates:

- S3 bucket `shopops-tfstate-<account-id>` with versioning, AES256 encryption,
  and public access blocked.
- DynamoDB table `shopops-tflock` for state locking.
- `backend.hcl` in both stacks.
- `terraform.tfvars` in both stacks, copied from the examples.
- A preflight check for `LabRole`, `LabEksClusterRole`, `LabInstanceProfile`,
  `vockey`, and the configured EKS version.

### 2. Edit the variable files

At minimum, set your public IP in `terraform/persistent/terraform.tfvars`:

```hcl
admin_cidrs = ["203.0.113.10/32"]  # replace with your public IP /32
```

Optional values to review:

| File | Variable | Default | Notes |
| --- | --- | --- | --- |
| persistent | `jenkins_instance_type` | `t3.small` | `t3.small` or `t3.medium` |
| persistent | `jenkins_volume_size` | `20` | Root EBS size in GiB; 16 is the practical minimum |
| persistent | `jenkins_key_name` | `vockey` | Lab key pair |
| persistent | `eks_version` | `1.33` | Pins the Jenkins kubectl client; keep equal to the ephemeral value |
| persistent | `cluster_name` | `eks-shopops` | Must match the ephemeral stack |
| persistent | `node_group_name` | `shopops-workers` | Lambda environment |
| persistent | `incident_bucket_expiration_days` | `7` | `0` disables expiry |
| ephemeral | `eks_version` | `1.33` | Must be offered in `us-east-1` |
| ephemeral | `eks_role_name` | `LabEksClusterRole` | Change only if the lab uses another name |
| ephemeral | `node_instance_type` | `t3.medium` | Keep within lab quota |
| ephemeral | `node_count` / min / max | `2` / `2` / `3` | Rubric requires 2 workers |
| ephemeral | `alarm_threshold` | `75` | CPU percent |

`github_hook_cidrs` defaults to the GitHub webhook ranges. Keep it if Jenkins
receives GitHub webhooks; otherwise remove it and allow only your admin IP.

### 3. Apply

```bash
bash terraform/scripts/up.sh
```

Or unattended:

```bash
bash terraform/scripts/up.sh --auto-approve --kubeconfig
```

The script applies `persistent` first, then `ephemeral`, and prints the Jenkins
URL, ECR registry, SNS topic, cluster name, and kubeconfig command.

### 4. Get the Jenkins password

SSH to the Elastic IP with the `vockey` key, then:

```bash
sudo cat /var/lib/jenkins/secrets/initialAdminPassword
```

The bootstrap log is `/var/log/shopops-user-data.log` (and cloud-init logs) if
Jenkins does not come up within a few minutes.

### 5. Destroy at the end of the session

```bash
bash terraform/scripts/down.sh --auto-approve
bash terraform/scripts/verify-clean.sh
```

Default `down.sh` removes only the ephemeral stack. Use `--all` to remove the
persistent stack too:

```bash
bash terraform/scripts/down.sh --all --auto-approve
bash terraform/scripts/verify-clean.sh --all
```

The state bucket and lock table are intentionally kept even with `--all`.

## Cross-stack contracts

The ephemeral stack reads these persistent outputs:

- `vpc_id`
- `public_subnet_ids`
- `sns_topic_arn`

The persistent stack also exports values used by the team:

| Output | Value / use |
| --- | --- |
| `ecr_registry` | `<account>.dkr.ecr.us-east-1.amazonaws.com` |
| `ecr_repository_urls` | Map: `ui`, `catalog`, `cart`, `orders`, `checkout` |
| `carts_table_name` | `shopops-carts` |
| `incidents_table_name` | `shopops-incidents` |
| `incident_bucket` | `shopops-incidents-<account>` |
| `sns_topic_arn` | `shopops-alerts` topic |
| `lambda_function_name` | `shopops-incident-handler` |
| `jenkins_public_ip` / `jenkins_url` | Jenkins access |
| `cluster_name` / `node_group_name` | Naming contract |

### Lambda environment

Terraform sets these variables on `shopops-incident-handler`:

```text
CLUSTER   = eks-shopops
NODEGROUP = shopops-workers
TABLE     = shopops-incidents
BUCKET    = shopops-incidents-<account-id>
```

The handler itself is owned by the monitoring/Lambda stream. Terraform packages
the repository `lambda/` directory into the function. Until `incident_handler.py`
is added there, the function deploys but invocations fail with a missing handler.

### Cart persistence

The cart chart defaults to `in-memory`. To use the Terraform table, the
Kubernetes values must set:

```yaml
app:
  persistence:
    provider: dynamodb
    dynamodb:
      tableName: shopops-carts
      createTable: false
dynamodb:
  create: false
```

The table schema is `id` (hash) with the `idx_global_customerId` GSI on
`customerId`, matching the upstream retail-store cart service. Pods obtain AWS
credentials from the node instance profile, so `LabEksClusterRole` must be able
to call DynamoDB. No IRSA role is created because the lab does not allow
Terraform to create IAM roles.

### EKS access

- Jenkins (`LabRole`) gets a `STANDARD` access entry plus
  `AmazonEKSClusterAdminPolicy` at cluster scope, so the pipeline can deploy.
- Worker nodes use `LabEksClusterRole`. EKS creates the managed node group
  access entry automatically; Terraform does not create a duplicate.
- The identity that runs `terraform apply` gets bootstrap cluster-admin through
  `bootstrap_cluster_creator_admin_permissions = true`.

## Wave 0 lab checks

Run these before relying on the pipeline. They are the assumptions that cannot
be proven with `terraform validate`.

```bash
# 1. EKS role name, trust policy, and attached policies
aws iam get-role --role-name LabEksClusterRole \
  --query 'Role.[RoleName,AssumeRolePolicyDocument]' --output json
aws iam list-attached-role-policies --role-name LabEksClusterRole --output table

# 2. LabRole ECR and Lambda baseline
aws iam list-attached-role-policies --role-name LabRole --output table
aws iam list-role-policies --role-name LabRole --output table

# 3. EKS versions offered in us-east-1
aws eks describe-cluster-versions --region us-east-1 \
  --query 'clusterVersions[].clusterVersion' --output text

# 4. Key pair and instance profile
aws ec2 describe-key-pairs --region us-east-1 --key-names vockey
aws iam get-instance-profile --instance-profile-name LabInstanceProfile
```

After the first apply, verify on the Jenkins instance:

```bash
aws sts get-caller-identity          # should show assumed-role/LabRole
aws ecr get-login-password --region us-east-1 | docker login --username AWS \
  --password-stdin <account>.dkr.ecr.us-east-1.amazonaws.com
```

Then verify the workers and node permissions:

```bash
aws eks update-kubeconfig --region us-east-1 --name eks-shopops
kubectl get nodes -o wide

# Node role must be able to use DynamoDB (cart persistence).
kubectl run awscli --rm -it --restart=Never \
  --image=public.ecr.aws/aws-cli/aws-cli:latest -- \
  dynamodb list-tables --region us-east-1
```

If the `awscli` pod cannot reach credentials, check the launch template IMDS hop
limit (set to 2) and the node role policies.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Jenkins UI unreachable | `admin_cidrs` contains your current public IP; security group port 8080; Elastic IP association; Jenkins service status |
| Jenkins cannot push to ECR | ECR repository policy grants `LabRole`; `LabRole` allows `ecr:GetAuthorizationToken`; Jenkins is actually using `LabInstanceProfile` |
| Jenkins cannot reach EKS | Access entry exists for `LabRole`; cluster is active; `aws eks update-kubeconfig` uses the same role |
| Workers not joining | `LabEksClusterRole` trust allows `ec2.amazonaws.com`; node role has `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly` (or lab equivalents) |
| `vpc-cni` add-on conflict | The stack uses `resolve_conflicts_on_create = "OVERWRITE"`; if a newer EKS default causes issues, inspect `aws eks describe-addon` |
| VPC destroy fails after `--all` | Kubernetes-created load balancers or ENIs remain. Delete `LoadBalancer` services and retry |
| `ResourceInUseException` on access entry | EKS already created the node group entry. The stack only creates the Jenkins entry, so this should not occur |
| Lambda invocation fails | `lambda/incident_handler.py` has not been added by the monitoring stream yet |
| State lock stuck | `aws dynamodb scan --table-name shopops-tflock`; remove the stale `LockID` only if no apply is running |
| Lab credentials expired | Restart the lab session, re-export credentials, rerun `up.sh` |

## Validation status

- `terraform fmt -recursive` passes.
- `terraform validate` passes for both stacks with AWS provider `5.100.0`.
- `terraform apply` has **not** been run locally because lab credentials were not
  available. The Wave 0 checks above and the first CloudShell apply remain.

## Cost and safety notes

- EKS control plane and workers are billable; destroy the ephemeral stack at
  the end of every session.
- `force_destroy` is enabled on the incident S3 bucket and ECR repositories so
  teardown does not get stuck.
- DynamoDB tables use on-demand billing and have PITR and deletion protection
  disabled to stay inside the lab.
- S3 public access is blocked and objects are encrypted with AES256.
- No `0.0.0.0/0` **ingress** rule is allowed for Jenkins; the `check` block
  fails the plan unless `allow_open_admin = true` is explicitly set. Egress is
  open so the instance can install packages and reach ECR, EKS, and GitHub.
