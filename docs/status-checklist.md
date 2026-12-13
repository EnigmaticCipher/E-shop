# ShopOps status checklist — verified 2026-12-12

Ticked only where the result was seen (command output on this machine).
Section paths in the teacher's brief (`terraform/shopops/`) differ from our
layout (`terraform/persistent/` + `terraform/ephemeral/`); checks were run
against the real layout.

## 0. Money

- [ ] Lab page budget — **you must note it there** (not visible from CLI)
- [x] Cluster created `2026-12-12T15:30:49+01:00` (`aws eks describe-cluster`)
- [x] Running instances: 2× `t3.medium` (nodes) + 1× `t3.small` (Jenkins `i-080f4432140722739`)
- [x] Clusters: `eks-shopops` only
- [x] Load balancers: classic `ace112208ab4d47719ccc97c2c49b99d` (ui Service); elbv2: none
- [x] Unattached volumes: empty
- [x] Elastic IPs: only Jenkins `54.173.8.165`
- [x] NAT gateways: none (public subnets + IGW design holds)
- [x] Estimate: ephemeral ≈ $0.18/h × ~1.2 h ≈ **$0.22**; Jenkins ≈ $0.026/h
- [ ] Cost Explorer screenshot — do in console
- [x] Stop-line policy: not relied on (no Budgets in lab) — agree one with the team

## 1. Terraform

- [x] `terraform fmt -check -recursive ephemeral persistent` — passes (after fmt fix of `persistent/ecr.tf`, `persistent/terraform.tfvars`)
- [x] `terraform validate` — both stacks OK
- [x] Remote state: S3 `shopops-tfstate-218855720664` has `persistent/` + `ephemeral/`; lock table exists (plans acquire it)
- [x] Second `terraform plan` — **No changes** in both stacks
- [x] VPC public subnets + IGW, no NAT (see §0)
- [x] Only `data` lookups for IAM (`aws_iam_role` data sources; no `aws_iam_*` resources)
- [x] Node group: 2× t3.medium Ready (`kubectl get nodes`)
- [x] DynamoDB `shopops-carts` GSI `idx_global_customerId`; `shopops-incidents` ACTIVE
- [x] ECR: `retail-ui/catalog/cart/orders/checkout`
- [ ] `terraform destroy` ephemeral + re-apply — **not done yet** (do before the defense)
- [ ] `tflint` / `checkov` — not installed/run yet
- [x] `docs/report.md` + `docs/decisions/terraform-lab-adaptations.md` explain run/destroy

## 2. Jenkins CI/CD

- [x] Jenkins opens `http://54.173.8.165:8080` (EIP attached, verified external 200)
- [x] Server tools (via SSM): Docker 29.1.3, Trivy 0.71.2, kubectl v1.33.0, Helm 3.16.3, AWS CLI 2.43.7
- [ ] GitHub webhook delivery success — webhook exists (repo settings), first ping failed when Jenkins was down; **redeliver/push and confirm in Recent Deliveries**
- [ ] Push-triggered build, image build, Trivy gate, ECR push — **ECR `retail-ui` has no images yet**; job `shopops-pipeline-test` exists on Jenkins but there is **no Jenkinsfile in the repo**
- [ ] Deploy stage / rollout — not done
- [x] Single deploy method decision needed (Helm recommended) — document when pipeline exists
- [ ] Jenkins→cluster access spike — EKS access entry for LabRole exists (Terraform), untested end-to-end
- [x] ECR push method limitation documented (repo policies grant push to LabRole; see `docs/decisions/terraform-lab-adaptations.md`)
- [x] Jenkins ports restricted (SG: your IP + friend IP + GitHub ranges; §6)

## 3. Kubernetes

- [x] `kubectl get deploy,pods,svc -n retail` — ui 2/2, catalog, carts, orders, checkout (+redis, mysql, postgresql) all Ready
- [x] Both probes live (verified `describe pod`: ui liveness/readiness/startup, catalog liveness/readiness; carts/orders/checkout by same template patch P1)
- [x] Requests/limits on all containers incl. databases/Redis (patch P3); nodes: cpu 6–19%, mem 65–74%
- [x] StatefulSets + PVCs `Bound` — on **local-path** (EBS CSI cannot get IAM in lab; fallback documented)
- [x] Patch P2: `grep my-secret-pw src/` clean
- [x] UI reachable at `http://ace112208ab4d47719ccc97c2c49b99d-197503705.us-east-1.elb.amazonaws.com` (HTTP only; HTTPS times out — CLB has no TLS listener)
- [x] Browse catalog / add to cart — `shopops-carts` scan shows an item
- [ ] Full checkout end-to-end browse — verify once in browser and screenshot
- [ ] Rolling update + rollback shown — not yet captured
- [x] HPA: ui 2–5 @ 50% (currently 1–2%)
- [ ] HPA scaled under load — not yet captured (load-generator manifest ready in `k8s/demo/`)
- [x] metrics-server: `kubectl top nodes` works
- [ ] Demo objects screenshot set (ReplicaSet delete-pod, StatefulSet persistence, ephemeral loss, NodePort, Ingress, ConfigMap/Secret) — manifests ready, evidence not captured
- [x] Cart credentials workaround documented as known limitation (`docs/decisions/terraform-lab-adaptations.md` §6-ish, `docs/report.md` §8); Secret `carts-aws` exists only in-cluster
- [x] Patches documented in `docs/decisions/chart-patches.md`

## 4. Monitoring

- [x] Monitoring pods Running; Grafana exposed via LoadBalancer (512Mi limit — 256Mi OOMKilled Grafana 13.3), stable 3/3; vmsingle has no PVC (retention 1d) — gp3 not used; access: `http://<grafana-elb-hostname>` (see §4 note in report) or port-forward
- [ ] Grafana screenshot with retail data — port-forward and capture
- [x] Grafana admin password not in Git (`git grep shopops-admin` empty; Secret `grafana-admin` only in-cluster)
- [ ] Dashboard JSON exported to repo — not done (chart default dashboards only)
- [x] `shopops-workload-health` VMRule operational; alert **test** (crash a pod) not yet done
- [ ] CloudWatch vs Grafana comparison written — draft in `docs/report.md` §9 evidence map, expand for the report
- [x] VictoriaMetrics justification in `docs/report.md`/values (memory, same PromQL)

## 5. Managed / serverless

- [x] Alarm `shopops-node-cpu-high` → SNS action verified
- [x] SNS → Lambda subscription active
- [x] `lambda/incident_handler.py` in repo and deployed
- [x] Pipeline proven by direct Lambda invoke: DynamoDB row + S3 JSON `20261212T143218Z-ShopOpsSelfTest.json`
- [ ] Checklist's `set-alarm-state` test — not run (invoke test only)
- [ ] Real CPU-load alarm — not run
- [x] **Cost alarm added:** `shopops-cost-high` (AWS/Billing `EstimatedCharges` > `cost_alert_threshold_usd`, default $40) → SNS → Lambda; handler records COST ALERT and **never scales** on it. Test (set-alarm-state) fired: DynamoDB row `shopops-cost-high#…` + S3 JSON, node group stayed at 2. Note: lab account currently publishes no EstimatedCharges data (`INSUFFICIENT_DATA`) — lab page remains source of truth

## 6. Security / FinOps

- [x] No real keys in Git: `git grep AKIA|AWS_SECRET_ACCESS_KEY|AWS_SESSION_TOKEN` matches only upstream dummies (`dummy` values, one template word) — review and note in report
- [x] Nothing sensitive tracked: `git ls-files` shows only `backend.hcl.example` files; `*.tfvars`, state, `.pem` ignored
- [x] Only lab roles (no IAM resources created)
- [x] Jenkins SG restricted: `/32` ×2 (you + friend) for 22/8080, GitHub ranges for 8080; node SG default EKS
- [x] IMDSv2 required: Jenkins instance + node launch template (`http_tokens=required`)
- [ ] End-of-session cleanup script run + verified — **not yet** (see §9)
- [ ] Cost screenshot per session — pending console visit

## 7. Documentation / defense

- [ ] README reproduce-from-scratch — `docs/report.md` + scripts exist; teammate fresh-clone test pending
- [x] Architecture in `docs/report.md` §1 (CLB not ALB, local-path fallback noted)
- [ ] Demo video, post-mortem, rehearsal — pending (team tasks)
- [x] Decision records: `docs/decisions/chart-patches.md`, `docs/decisions/terraform-lab-adaptations.md`
- [x] Differences/limitations listed honestly (`docs/report.md` §6, §8)

## 8. Repo hygiene

- [x] Upstream `terraform/ecs|apprunner|eks|lib` untouched
- [x] `.gitignore` covers state, `.terraform`, `backend.hcl`, `*.tfvars`, `*.zip` (lockfile line fixed 2026-12-12)
- [x] `.terraform.lock.hcl` present in both stacks (now committable — **commit it**)
- [ ] Everything pushed — branch `terraform`, ~44 uncommitted files at last check; commit + push pending

## 9. End of every session (never skip)

```bash
bash terraform/scripts/session-down.sh
```

This deletes the LB Services, destroys the ephemeral stack (cluster + nodes +
ELBs), **stops** the Jenkins instance, and prints the §0 verification lists.
Start of next session: `bash terraform/scripts/session-up.sh` (starts Jenkins,
re-applies Terraform, redeploys the app; re-inject carts credentials if the lab
session rotated them — see `docs/report.md` §8).

Manual equivalent, if ever needed:

```bash
kubectl delete svc --all -n retail
helm uninstall monitoring -n monitoring --ignore-not-found   # release name: monitoring
kubectl delete pvc --all -n retail
kubectl delete pvc --all -n monitoring
bash terraform/scripts/down.sh --auto-approve
aws ec2 stop-instances --instance-ids <jenkins-id>
```

Verify all lists from section 0 are empty (except disks/state and the retained
Elastic IP). Note the remaining budget and the time. Only then end the lab
session. Remember that the lab restarts stopped instances at the next session
start — `session-up.sh` tolerates either state.
