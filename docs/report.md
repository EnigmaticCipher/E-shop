# ShopOps on EKS — implementation report

**Scope:** deploy the retail-store sample application (five microservices) to
Amazon EKS using the upstream Helm charts, with our own values, probes,
resource limits, HPA, persistence and rollback; provision the supporting AWS
infrastructure with Terraform; demonstrate the Kubernetes objects required by
the rubric.

**Status at the time of writing:**

| Part | State |
|---|---|
| Tooling (Terraform, AWS CLI, Helm) | done |
| Terraform persistent stack | applied and verified |
| Terraform ephemeral stack (EKS) | apply running (cluster + node group + add-ons) |
| Helm releases | not started (needs the cluster) |
| Monitoring stack | values validated offline against chart 0.100.2 |
| Demo evidence | Lambda pipeline proven; cluster-side evidence pending |

---

## 1. Target architecture

```
                         Internet
                            │
                 ┌──────────▼──────────┐
                 │  Service ui (CLB)   │  LoadBalancer, port 80
                 └──────────┬──────────┘
                            │ ClusterIP
   ┌────────────┬───────────┼───────────┬─────────────┐
   ▼            ▼           ▼           ▼             ▼
catalog       carts       orders     checkout         ui
 (Go)        (Java)      (Java)      (Node)         (Java)
   │            │           │           │
   ▼            ▼           ▼           ▼
 MySQL      DynamoDB   PostgreSQL     Redis
 (StatefulSet) (shopops-carts) (StatefulSet) (Deployment)
   │                        │
   └──── gp3 PVCs ──────────┘
```

Supporting AWS services: ECR (one repository per service), SNS + Lambda +
DynamoDB + S3 for the incident pipeline, CloudWatch alarm on node CPU, Jenkins
on EC2 for CI.

Region `us-east-1`, account `218855720664`, namespace `retail`, release names
`ui`, `catalog`, `carts`, `orders`, `checkout`.

---

## 2. Tools installed and pinned

| Tool | Version | Note |
|---|---|---|
| Terraform | 1.17.3 | winget package; state in S3 + DynamoDB lock |
| AWS CLI v2 | 2.43.7 | credentials from the Learner Lab (`voclabs` role) |
| Helm | 3.22.2 | the 3.x line, not Helm 4 (chart API compatibility) |
| kubeconform | 0.8.0 | offline manifest validation only, not a runtime dependency |

`aws configure set region us-east-1` pins the region; identity verified with
`aws sts get-caller-identity`.

---

## 3. Infrastructure as code

### 3.1 Bootstrap (one-time)

`terraform/scripts/bootstrap.sh` created:

* S3 state bucket `shopops-tfstate-218855720664` (versioned, AES256, public
  access blocked);
* DynamoDB lock table `shopops-tflock`;
* `backend.hcl` for both stacks and `terraform.tfvars` from the examples;
* the incident bucket `shopops-incidents-218855720664` (see §6.4);
* preflight checks for the lab IAM roles, instance profile, key pair and EKS
  versions.

### 3.2 Persistent stack — applied

Creates what survives a cluster rebuild:

| Resource | Detail |
|---|---|
| VPC | `10.0.0.0/16`, DNS hostnames enabled |
| Subnets | two public `/20` subnets in `us-east-1a`/`us-east-1b`, ELB tags |
| Networking | internet gateway, public route table, associations |
| Jenkins | `t3.small`, 20 GiB gp3, Elastic IP `54.173.8.165`, security group limited to our public IP `/32` for 22/8080 plus GitHub webhook ranges for 8080 |
| ECR | `retail-ui`, `retail-catalog`, `retail-cart`, `retail-orders`, `retail-checkout`, scan on push, keep last 10 images, push policy for `LabRole` |
| DynamoDB | `shopops-carts` (hash `id`, GSI `idx_global_customerId`), `shopops-incidents` |
| Incident pipeline | SNS `shopops-alerts` → Lambda `shopops-incident-handler` (Python 3.12) → S3 + DynamoDB, log group 7 days |
| Incident bucket | private, AES256, `BucketOwnerEnforced`, `incidents/` expires after 7 days |

Outputs: Jenkins URL, ECR registry, table names, subnet IDs, VPC ID, SNS ARN.

**Proven live:** a manual alarm invocation returned `200`, wrote
`incidents/20261212T143218Z-ShopOpsSelfTest.json` to S3 and the matching item to
DynamoDB, and recorded the (then impossible) node-group scaling attempt as a
non-fatal message.

### 3.3 Ephemeral stack — applying

| Resource | Detail |
|---|---|
| EKS control plane | `eks-shopops`, version 1.33, public endpoint, `API_AND_CONFIG_MAP`, cluster creator admin |
| Managed node group | `shopops-workers`, 2 × `t3.medium`, AL2023, min 2 / max 3, launch template with IMDSv2 and hop limit 2 |
| Add-ons | `vpc-cni` with prefix delegation, `aws-ebs-csi-driver`, `metrics-server` |
| Access | EKS access entry for `LabRole` with `AmazonEKSClusterAdminPolicy` (for Jenkins) |
| Alarm | `shopops-node-cpu-high`, ASG CPU > 75 % for 3 minutes → SNS |

The launch template hop limit of 2 is deliberate: it lets pods reach the
instance metadata service to pick up the node role, which is how the cart
service is expected to reach DynamoDB without static credentials.

---

## 4. Kubernetes delivery

### 4.1 Charts and values

Upstream charts are used as-is: `src/<service>/chart`, version **1.6.3**.
Our overrides live in `k8s/values/`:

| Release | Chart | Key choices |
|---|---|---|
| `catalog` | `src/catalog/chart` | MySQL provider, generated secret (empty password in values), no OpenSearch, 5 Gi gp3 |
| `carts` | `src/cart/chart` | DynamoDB provider, table `shopops-carts`, in-chart DynamoDB Local disabled |
| `orders` | `src/orders/chart` | PostgreSQL provider, in-memory messaging (no RabbitMQ), postgres `16.16` from public ECR, 5 Gi gp3 |
| `checkout` | `src/checkout/chart` | Redis provider, orders endpoint, Redis from public ECR |
| `ui` | `src/ui/chart` | four backend endpoints, `LoadBalancer`, HPA 2–5 at 50 % CPU of a 200 m request |

No secret is stored in Git. Database passwords are generated by the charts and
reused on upgrade through a `lookup` of the existing Secret.

### 4.2 Chart patches (8 files, 95 insertions, 1 deletion)

| Patch | Change | Why |
|---|---|---|
| P1 | liveness probe on all five Deployments; startup + liveness on the three Java services (`/actuator/health/liveness`), `/health` on catalog and checkout | Upstream only shipped a readiness probe |
| P2 | MySQL `MYSQL_ROOT_PASSWORD` read from the chart-generated Secret key instead of `my-secret-pw` | No password in a template |
| P3 | CPU/memory requests and limits for MySQL, PostgreSQL and Redis, taken from values | Database pods had no resources |
| P4 | Redis readiness + liveness via `redis-cli ping` | Redis had no probes |

Full diffs and re-application notes: `docs/decisions/chart-patches.md`.

### 4.3 Supporting manifests

| File | Purpose |
|---|---|
| `k8s/namespace.yaml` | `retail` |
| `k8s/storageclass-gp3.yaml` | `ebs.csi.aws.com`, `WaitForFirstConsumer`, default class |
| `k8s/monitoring-values.yaml` | VictoriaMetrics stack, Grafana password from an existing Secret only |
| `k8s/vmrule-crashloop.yaml` | alerts for restart loops, not-ready, pending, unschedulable, OOMKilled |
| `k8s/demo/*` | ReplicaSet, NodePort, emptyDir vs PVC, HPA load generator |
| `scripts/shopops/up.sh` | idempotent deploy: namespaces, StorageClass, five releases in dependency order, optional credential injection, monitoring, endpoint |

### 4.4 Deployment order

`catalog → carts → orders → checkout → ui`, each with `--wait`. Monitoring is
installed last and its failure does not block the application.

---

## 5. Validation performed (offline)

| Check | Result |
|---|---|
| `helm lint` on the five charts with our values | 5/5 pass |
| `helm template` + `kubeconform -strict` | 35 resources, 0 invalid |
| Raw manifests (`k8s/`) | 10 valid, 1 skipped (VMRule CRD schema) |
| Rendered probes | 6 liveness, 6 readiness, 3 startup |
| `my-secret-pw` anywhere in the tree | 0 occurrences |
| Database resources | MySQL 100 m/256 Mi, PostgreSQL 100 m/256 Mi, Redis 25 m/64 Mi |
| Claims | both 5 Gi, `storageClassName: gp3` |
| Object names | `ui`, `catalog`, `carts`, `orders`, `checkout`, `catalog-mysql`, `orders-postgresql`, `checkout-redis` |
| Monitoring chart | renders against pinned 0.100.2, CRDs present, Grafana reads `grafana-admin` |
| Script syntax | `bash -n` clean for both shell scripts |

---

## 6. Problems found and how they were fixed

### 6.1 Lab role names are generated

`LabEksClusterRole` does not exist under that name, and the control-plane role
cannot be reused for the node group (its trust policy only allows
`eks.amazonaws.com`). Added `node_role_name`, a `data.aws_iam_role.nodes` lookup
and used it in `nodes.tf`; both exact names are in `ephemeral/terraform.tfvars`,
and `bootstrap.sh` now discovers them and prints them.

### 6.2 ECR repository policy rejected

`SetRepositoryPolicy` refuses a statement containing `Resource`. Removed it;
the repository is implied by the API call.

### 6.3 SNS topic policy rejected

`sns:*` fails validation with "action out of service scope". Replaced with the
concrete actions.

### 6.4 SCP denies S3 object-lock reads

The account explicitly denies `s3:GetBucketObjectLockConfiguration`. The AWS
provider calls it on every refresh of `aws_s3_bucket` (verified in v5.100 and in
v6 `main`), so Terraform cannot manage any bucket here. The incident bucket is
created and guarded by `bootstrap.sh` with the AWS CLI; Terraform only keeps its
name, and `down.sh --all` removes it.

### 6.5 Lambda had no source

`lambda/` contained only `.gitkeep`, so the archive was empty and
`CreateFunction` failed. Wrote `lambda/incident_handler.py`: stores each alarm in
S3 and DynamoDB and, on `ALARM`, raises the node group size by one up to the
maximum; scaling errors are logged, never raised.

### 6.6 Image availability and cost

The chart default PostgreSQL `16.1` is gone from the public ECR mirror, so it is
pinned to `16.16`. Redis is pulled from the public ECR mirror to avoid Docker Hub
rate limits. The `ui` CPU request is 200 m so the 50 % HPA target sits above JVM
idle.

### 6.7 State bucket deprecation warning

Terraform 1.17 warns that `dynamodb_table` is deprecated in favour of
`use_lockfile`. It is only a warning; the configured lock table works.

---

## 7. Operations

```bash
# bring the infrastructure up
bash terraform/scripts/up.sh --auto-approve --kubeconfig

# deploy the application
cd E-shop
bash scripts/shopops/up.sh                  # add INJECT_AWS_CREDS=1 if the node role cannot reach DynamoDB

# tear down (keeps EKS removed, persistent kept)
bash terraform/scripts/down.sh --auto-approve
bash terraform/scripts/down.sh --all --auto-approve
```

`up.sh` prints the UI load-balancer hostname when it appears, or a
`kubectl port-forward` fallback while it is pending. Grafana's password is
generated and printed once when `GRAFANA_ADMIN_PASSWORD` is unset; it is never
written to disk.

---

## 8. Known limitations

* **EBS CSI has no IRSA.** The add-on installs, but the controller uses the node
  role, which lacks EBS permissions, so `gp3` claims may stay `Pending`. Fallback:
  Rancher local-path, documented in `docs/k8s-demos.md` §8; volumes then survive
  pod deletion, not node replacement.
* **Cart credentials.** The node role has no DynamoDB permission. The default is
  the instance role through IMDS; if it fails, `INJECT_AWS_CREDS=1` copies the
  current lab session into a Secret at deploy time. That Secret is short-lived,
  like the lab session.
* **Lab session lifetime.** Temporary credentials expire when the lab ends; AWS
  calls fail until they are refreshed.
* **LoadBalancer.** The in-tree cloud provider should create a classic ELB with
  the attached `AmazonEKSLoadBalancingPolicy`; if the service stays pending, use
  port-forward and say why. No ALB/NLB annotations are used (they need the AWS
  Load Balancer Controller, deliberately out of scope).
* **Persistence is not durable across `terraform destroy`.** It survives pod
  deletion, which is what the demo claims.

---

## 9. Evidence map for the defense

| Rubric item | Where | Status |
|---|---|---|
| Namespace, deployments, services | `kubectl get all -n retail` | after deploy |
| Probes | `kubectl describe pod`, §4 of `docs/k8s-demos.md` | rendered, live check pending |
| Rolling update + rollback | `helm upgrade … --set image.tag=1.6.2`, `helm rollback` | after deploy |
| HPA | `kubectl get hpa -n retail`, load generator | after deploy |
| StatefulSet + PVC | `catalog-mysql`, `orders-postgresql`, marker row | after deploy |
| ephemeral vs persistent | `demo` namespace | after deploy |
| ClusterIP / NodePort / LoadBalancer | §9 of `docs/k8s-demos.md` | after deploy |
| ConfigMap / Secret | chart objects, base64 explanation | after deploy |
| Monitoring + alert rule | Grafana, `kubectl get vmrule -n monitoring` | after deploy |
| Incident pipeline | Lambda smoke test | **done** |

---

## 10. Next steps

1. Finish the ephemeral apply and run
   `aws eks update-kubeconfig --name eks-shopops --region us-east-1`.
2. `kubectl get nodes` → 2 nodes Ready; `kubectl get sc` → gp3.
3. `bash scripts/shopops/up.sh`.
4. If PVCs stay `Pending` → local-path fallback; if carts log
   `AccessDenied`/`Credential` errors → rerun with `INJECT_AWS_CREDS=1`.
5. Capture the §9 evidence (screenshots still count as evidence; commands are in
   `docs/k8s-demos.md` §13).
6. Commit the chart patches and the new `k8s/`, `docs/`, `scripts/shopops/`,
   `lambda/` paths as one reviewable commit.
