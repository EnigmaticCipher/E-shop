# Team contributions & evidence map

Team of three. Everything below was consolidated into **`prod`**
(`770dfbe`) on 2026-12-13: terraform + CI/CD + test + monitoring branches
merged, conflicts resolved in favor of the live-proven versions (details in
§4). Attribution is from commit authorship (`git log`), not memory.

| Member | GitHub | Main area |
|---|---|---|
| Mohcene Dhia Eddine | `EnigmaticCipher` | Terraform / EKS / Kubernetes / monitoring ops / docs |
| Anas | `anasalmighty11-tech` | Jenkins CI/CD pipeline |
| Chakib | `chakibking` | VictoriaMetrics monitoring (first version), Lambda v1 |

---

## 1. Mohcene — Terraform, EKS, Kubernetes, ops, documentation

**Commits:** `c000227` (persistent+ephemeral stacks), `420fe7e` (vars + Jenkins JRE), `2ece9b0`/`2f7175a` (Jenkins GPG keyring fix), `0988648` (Helm values/patches, monitoring deploy, Lambda handler, session scripts), `15b091e` (merge), plus the `prod` consolidation merges.

**Delivered:**

- Terraform two-stack design (persistent survives sessions / ephemeral destroyed nightly), S3+DynamoDB remote state, bootstrap script
- Lab adaptations: generated IAM role names + separate node-role lookup, CLI-managed incident bucket (SCP blocks `GetBucketObjectLockConfiguration`), ECR policy without `Resource`, SNS explicit actions, EBS CSI blocked → local-path StorageClass
- Jenkins EC2 repaired live (2026 signing-key rotation `NO_PUBKEY 7198F4B714ABFC68`, Java 21) via SSM; template fixed
- EKS cluster deployed (1.33, 2× t3.medium), 5 Helm releases with values (`k8s/values/`), chart patches P1–P4 (probes, MySQL password from Secret, DB/Redis resources) — `docs/decisions/chart-patches.md`
- Monitoring deployed and fixed (Grafana OOM 256Mi→512Mi, LoadBalancer exposure), VMRule alerts
- Lambda incident handler v2: CPU alarm → node-group scale-up, **cost alarm** (`shopops-cost-high`) → COST ALERT record, never scales on cost
- `session-up.sh` / `session-down.sh` (destroy ephemeral + stop Jenkins; fixed PVC-delete deadlock with `--wait=false`)
- Evidence executed on video: rolling update + `helm rollback`, HPA scale test (ui CPU 415%, 2→5 replicas at 30 generator pods), ReplicaSet recreation, ephemeral-vs-persistent pair, MySQL marker-row survival, NodePort internal test, CrashLoop alert firing, checkout flow
- Docs: `docs/report.md`, `docs/k8s-demos.md`, `docs/status-checklist.md`, `docs/unfinished.md`, `docs/decisions/terraform-lab-adaptations.md`

**Defense Q&A he owns:** Why two stacks? Why local-path not gp3/EBS? How does state locking/recovery work (force-unlock + `state push errored.tfstate` after the interrupted destroy)? Cost per hour (~$0.22 ephemeral / ~$0.03 Jenkins)? Why is Grafana→SNS skipped (IRSA/role limits, §9 of unfinished)?

## 2. Anas — Jenkins CI/CD pipeline

**Commits:** `f73f33c` (terraform layout scaffold), `aade76e`→`c640dd3` (CI/CD branch), `e72e73f`→`b4c1fd0` (test branch hardening).

**Delivered:**

- `Jenkinsfile`: change detection per service → Docker build → **Trivy gate** (`--severity CRITICAL --ignore-unfixed --exit-code 1`, scan *before* push) → ECR push → EKS deploy (Helm) + rollout verification
- GitHub webhook wired end-to-end (push → automatic build, proven live); pipeline fixed through real failures (cart→carts deployment mapping `120b30f`, rollout-failure diagnostics `b4c1fd0`)
- Per-service pipeline validation: ui, catalog, cart, orders, checkout builds triggered and proven (`test` branch commits)
- Trivy risk acceptance documented: `.trivyignore` per service (ui: 2 spring-webflux CVEs `a97d786`; checkout: 2 CVEs `c9bef81`; orders: 1 CVE `b3ac7bb`) + `docs/decisions/trivy-risk-acceptance.md`, `docs/jenkins.md`, `docs/decisions/jenkins-eks-access.md`
- Jenkins EC2 user-data first version (Ubuntu 24.04, `c3a292f`), then deduplicated in favor of the Terraform template (`1eadc68`: "template in terraform branch is the source")

**Defense Q&A he owns:** How does a push become a deployment, step by step? Where exactly does the Trivy gate sit and why scan-before-push? How were the accepted CVEs decided/documented? How does Jenkins authenticate to ECR (repository policies → LabRole) and to the cluster (EKS access entry)?

## 3. Chakib — Monitoring (first version) & Lambda v1

**Commits:** `f1e20a2`, `fa01593`, `b1b5abe` (monitoring branch).

**Delivered:**

- VictoriaMetrics stack manifests first cut: `k8s/monitoring-values.yaml` (lightweight sizing attempt), `k8s/vmrule-crashloop.yaml` with the fast waiting-reason CrashLoopBackOff rule, `k8s/storageclass-gp3.yaml`
- Lambda incident handler **v1** (`lambda/incident_handler.py`, 52 lines: SNS parse → scale node group) — the functional ancestor of the deployed v2
- Local-dev `docker-compose.yaml` (full local stack incl. DynamoDB-Local, RabbitMQ variants) and `excuted_commends.md` run notes

**Defense Q&A he owns:** Why VictoriaMetrics over Prometheus (memory, same PromQL)? What does each VMRule alert detect, and why does the waiting-reason rule react faster than restart counting? What did the Lambda v1 do, and what did Mohcene's v2 add (cost branch, scaling gate, direct-invoke parsing)?

## 4. Integration into `prod` (2026-12-13)

Merge order into `prod`: `terraform` (fast-forward) → `CI/CD` (clean) → `test` (clean, README notes only) → `monitoring` (4 add/add conflicts).

| Conflicted file | Resolution | Reason |
|---|---|---|
| `k8s/monitoring-values.yaml` | terraform version | Grafana LoadBalancer + 512Mi (256Mi OOMKilled Grafana 13.3 in theirs) |
| `lambda/incident_handler.py` | terraform version (v2) | Adds cost-alarm branch, CPU-only scaling gate, dual payload parsing |
| `k8s/vmrule-crashloop.yaml` | ours + grafted rule | Kept 5 rules; added monitoring branch's fast `PodCrashLoopBackOff` waiting-reason rule (now 6 rules) |
| `k8s/storageclass-gp3.yaml` | terraform version | Documented non-default by design (EBS CSI blocked in lab) |

Kept as-is from monitoring: `docker-compose.yaml`, `excuted_commends.md`.
Also carried into prod: fixed `session-down.sh` (verbose + `--wait=false`).

Secret scan before push: 0 AWS key-pattern hits; compose file uses only
`${DB_PASSWORD}` references and upstream `dummy` placeholders. `tfvars`,
`backend.hcl`, state files remain gitignored.

## 5. Evidence index (where to find proof)

| Claim | Evidence |
|---|---|
| Terraform apply/plan clean | `docs/status-checklist.md` §1 (validate ✓, second plan "No changes") |
| Jenkins auto-build on push + Trivy gate | Anas's pipeline runs on Jenkins EC2; ECR images per service; `.trivyignore` + risk docs on `prod` |
| App deploys, probes, HPA, rollback | Mohcene's videos (rolling update/rollback, HPA 415%→5 replicas, demo ns) |
| Persistence | MySQL marker row before/after pod delete; ephemeral-vs-persistent `hello` test (video) |
| Alert pipeline | Lambda self-test + cost-alarm test rows in DynamoDB `shopops-incidents`, S3 JSONs; VMRule firing (video) |
| Cost control | `session-down.sh` runs; §0 lists empty after teardown; cost alarm deployed |
| Money | Lab budget page + Cost Explorer (console screenshots, §0) |

## 6. Known limitations (state them before the teacher finds them)

1. EBS CSI blocked by lab SCP → local-path volumes (survive pod deletion, not node loss)
2. Cart DynamoDB access via session-credential Secret injection (tokens expire with lab session; not in Git)
3. `EstimatedCharges` reports $0 in the lab account → cost alarm wired/tested, lab-page budget is the real guardrail
4. Grafana→SNS alert forwarding skipped (no IRSA/role path in lab) — decision in `docs/unfinished.md` §9
5. Terraform backend `dynamodb_table` deprecation warning — migration queued in `docs/unfinished.md` §8
6. Ingress controller not installed (decision pending, `docs/unfinished.md` §5)
