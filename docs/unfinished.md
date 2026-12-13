# Unfinished — Kubernetes demo evidence

Everything below is **prepared in manifests/scripts but not yet applied or
captured**. Live state (5 releases, probes, PVCs, HPA, services, monitoring)
is recorded in `docs/status-checklist.md` and `docs/report.md`.

Save screenshots/outputs under `docs/evidence/k8s/` as you complete each item.

---

## 1. Demo namespace objects (manifests ready, not applied)

Files: `k8s/demo/{namespace,replicaset,nodeport,persistence,load-generator}.yaml`

- [ ] Apply demo namespace + objects:

  ```bash
 
  ```

- [ ] **ReplicaSet demo:** delete a `demo-web` pod → ReplicaSet recreates it (screenshot `kubectl get pods -n demo -w`)
- [x] **NodePort demo:** from inside the cluster `wget http://<node-ip>:30080` (screenshot) — done 2026-12-12 via Service DNS (`nodeport demo on demo-nodeport-…mk4nh`)
- [x] **Ephemeral vs persistent:** write `/data/file` in `demo-ephemeral`, delete pod, recreate → gone; same for `demo-persistent-0` → data remains (screenshots) — done 2026-12-12 (persistent `hello` survived StatefulSet recreation; ephemeral came back empty)
- [ ] **StatefulSet persistence (app DB):** marker row in MySQL → delete `catalog-mysql-0` → row still there (commands in `docs/k8s-demos.md` §7)

## 2. Rolling update + rollback (ui)

Manifests/commands ready in `docs/k8s-demos.md` §5. Not yet executed:

- [x] `helm upgrade ui … --set image.tag=1.6.2 --wait` — done 2026-12-12 (evidence: old RS scaled 0, new RS 2/2, `helm history` rev1 superseded → rev2 deployed, rollout successful; RS-watch screenshot optional)
- [x] `helm history ui -n retail` screenshot
- [x] `helm rollback ui <prev-revision> -n retail --wait` + `kubectl rollout status deployment/ui -n retail` — done 2026-12-12 (rev 3 "Rollback to 1", deployed, rollout successful)

## 3. HPA scale test

Load generator manifest ready (`k8s/demo/load-generator.yaml`, starts at 0 replicas):

- [x] `kubectl scale deployment/load-generator -n demo --replicas=8` then `30` — done 2026-12-12 (ui CPU spiked to 415%, HPA scaled ui 2 → 4 → 5; 8 generator pods alone only reached ~23%, 30 pods were needed)
- [x] Screenshot `kubectl get hpa ui -n retail -w` climbing 2 → 5 (target 50%) — captured by user 2026-12-12
- [x] Scale load back to 0, screenshot return to 2 — captured by user 2026-12-12

## 4. Alert test (monitoring)

VMRule `shopops-workload-health` is operational; firing it is unproven:

- [ ] Crash a pod (e.g. OOM demo from `docs/k8s-demos.md` §11) and screenshot the alert in Grafana/vmalert
- [ ] Grafana screenshot with retail namespace data (LB URL in `docs/status-checklist.md` §4)

## 5. Ingress (optional — not installed)

- [ ] Decide: install ingress-nginx on EKS **or** keep Ingress documented-only (chart renders it with `ingress.enabled=true`; no controller installed by design)
- [ ] If installed: screenshot `kubectl get ingress -n retail` + working URL

## 6. Checkout end-to-end browse

- [ ] Browser: catalog → add to cart → checkout completes (screenshot); verify item in `shopops-carts`

## 7. gp3 / EBS persistence (blocked by lab SCP)

- [ ] Not completable in this lab account: SCP denies `iam:AttachRolePolicy`, so EBS CSI cannot get permissions; persistence runs on local-path (documented limit). Revisit only in a non-lab account: attach `AmazonEBSCSIDriverPolicy`, repoint charts to `gp3`.

## 8. Terraform backend deprecation: `dynamodb_table` → `use_lockfile`

Every command currently warns:

```
Warning: Deprecated Parameter
The parameter "dynamodb_table" is deprecated. Use parameter "use_lockfile" instead.
```

Cosmetic today (locking still works), but a future Terraform may drop the DynamoDB lock. Migrate during downtime, **not** mid-session:

- [ ] In `terraform/scripts/bootstrap.sh` templates + both `backend.hcl` files: replace `dynamodb_table = "shopops-tflock"` with `use_lockfile = true` (S3-native `.tflock` locking)
- [ ] Re-init with state migration: `terraform init -migrate-state -backend-config=backend.hcl` in both stacks (answer yes)
- [ ] Verify: no warning on next plan, `terraform plan` still shows **No changes** in both stacks
- [ ] Decide on the now-unused `shopops-tflock` DynamoDB table: keep (harmless, pay-per-request ≈ $0 when idle) or delete manually with `aws dynamodb delete-table` — update `docs/status-checklist.md` §0/§1 wording accordingly
- [ ] Note: `bootstrap.sh` recreates the lock table on a fresh account — remove/adjust that block if the table is dropped

## 9. Optional: Grafana/vmalert alerts → SNS → Lambda — **SKIPPED (decision)**

Decided 2026-12-12: role/IRSA limitations in the Learner Lab make direct SNS
publishing from Alertmanager impractical (node role cannot `sns:Publish`,
attaching policies is SCP-denied). CloudWatch→SNS→Lambda stays the only alert
path; Grafana/vmalert remains visibility-only. Revisit only in a real account
with IRSA.

Original options, for the record:

- [ ] Option A (direct): Alertmanager `sns_configs` on topic `shopops-alerts` with SigV4. **Blocked in lab**: needs an assumable role (IRSA) or static credentials; node role cannot `sns:Publish`.
- [ ] Option B (recommended if pursued): Alertmanager `webhook_configs` → Lambda Function URL (or API Gateway) → Lambda republishes to SNS + stores the incident like the CloudWatch path. Needs: function URL + auth token header, payload mapping (Alertmanager JSON ≠ CloudWatch alarm JSON), dedup/grouping rules.
- [ ] Keep CloudWatch→SNS for node CPU + cost regardless; use Grafana path only for Kubernetes alerts (e.g. CrashLoopBackOff VMRule).
