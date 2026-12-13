# Kubernetes demos

Every command below runs against the EKS cluster (`eks-shopops`, namespace
`retail`) unless it says otherwise. _Demo objects_ live in the `demo` namespace.

Quick map of what proves what:

| Concept | Object | Section |
|---|---|---|
| Pod, Deployment, ReplicaSet | `ui`, `catalog`, `carts`, `orders`, `checkout` | 4, 5 |
| Rolling update and rollback | `ui` (Helm revisions) | 5 |
| HorizontalPodAutoscaler | `ui` (2 to 5 replicas) | 6 |
| StatefulSet + PersistentVolumeClaim | `catalog-mysql`, `orders-postgresql` | 7 |
| Non-persistent vs persistent | `demo-ephemeral`, `demo-persistent` | 8 |
| ClusterIP / NodePort / LoadBalancer | services, `demo-nodeport` | 9 |
| ConfigMap / Secret | chart-generated objects | 10 |
| Ingress | ui chart (controller optional) | 9.4 |

---

## 1. Preconditions

```bash
aws sts get-caller-identity                 # lab session is active
aws eks update-kubeconfig --name eks-shopops --region us-east-1
kubectl get nodes
helm version --short
```

Images: all five application images are pinned to chart version `1.6.3` from
`public.ecr.aws/aws-containers/...`; PostgreSQL is pinned to `16.16` because the
public ECR mirror no longer carries the chart default `16.1`.

---

## 2. Deploy

```bash
bash scripts/shopops/up.sh
```

Expected: `catalog`, `carts`, `orders`, `checkout`, `ui` Deployments, two
StatefulSets (`catalog-mysql`, `orders-postgresql`), the `checkout-redis`
Deployment, two `gp3` PVCs `Bound`, and an HPA for `ui` showing `2` replicas.

Options that matter on demo day:

| Variable | Effect |
|---|---|
| `INJECT_AWS_CREDS=1` | create `carts-aws` from the current AWS env vars and attach it to `deployment/carts` (use if the node role cannot reach DynamoDB) |
| `WITH_MONITORING=0` | skip VictoriaMetrics/Grafana |
| `GRAFANA_ADMIN_PASSWORD` | Grafana password; when unset the script generates one and prints it once |
| `SKIP_KUBECONFIG=1` | keep the kubeconfig you already have |
| `VM_CHART_VERSION=x.y.z` | pin the monitoring chart |

---

## 3. Inventory

```bash
kubectl get all,ingress,pvc,hpa -n retail
kubectl get pods -n retail -o wide
kubectl get sts,pvc,pv -n retail
kubectl get sc
```

Names are stable and match the rubric wording: Deployments `ui`, `catalog`,
`carts`, `orders`, `checkout`; container names identical to the service name.

---

## 4. Probes (patch P1 + P4)

```bash
kubectl describe pod -n retail -l app.kubernetes.io/name=ui | sed -n '/Liveness/,/Ready/p'
kubectl get pod -n retail -l app.kubernetes.io/name=catalog -o jsonpath='{.items[0].spec.containers[0].livenessProbe}'; echo
kubectl get pod -n retail -l app.kubernetes.io/name=carts -o jsonpath='{.items[0].spec.containers[0].startupProbe}'; echo
kubectl get pod -n retail -l app=checkout-redis -o jsonpath='{.items[0].spec.containers[0].readinessProbe}'; echo
```

Every application container shows **Liveness** and **Readiness**; the Java ones
also show a **Startup** probe. MySQL, PostgreSQL and Redis carry resources
(patch P3) and Redis carries both probes (patch P4).

---

## 5. Deployment, ReplicaSet, rolling update, rollback

### 5.1 Controller basics

```bash
kubectl get deploy -n retail
kubectl get rs -n retail
kubectl scale deployment/catalog -n retail --replicas=2
kubectl delete pod -n retail -l app.kubernetes.io/name=catalog --field-selector=status.phase=Running --wait=false
kubectl get pods -n retail -l app.kubernetes.io/name=catalog -w
```

Deleting a pod shows the ReplicaSet creating a replacement. Note that scaling a
Helm-managed Deployment by hand is drift; `up.sh` or any `helm upgrade` restores
the value from `k8s/values/`.

### 5.2 Rolling update (Helm, not `kubectl set image`)

```bash
# in one terminal
kubectl get rs -n retail -w

# in another: a real, existing tag one release behind
helm upgrade ui src/ui/chart -n retail --reuse-values --set image.tag=1.6.2 --wait
kubectl rollout status deployment/ui -n retail
helm history ui -n retail
kubectl get rs -n retail -l app.kubernetes.io/name=ui
kubectl describe deploy ui -n retail | grep -A2 Strategy
```

`--reuse-values` keeps everything from `k8s/values/ui.yaml` and only changes the
tag, so the endpoint list and HPA survive. Two ReplicaSets are briefly visible:
the old one draining (maxUnavailable 1) and the new one starting.

### 5.3 Rollback

```bash
helm history ui -n retail              # find the previous revision, usually 1
helm rollback ui 1 -n retail --wait
helm history ui -n retail
kubectl rollout history deployment/ui -n retail
```

`helm rollback` replays the stored manifest of the previous revision, so the
generated database password is not re-rendered. `kubectl rollout undo` also works
on the Deployment, but Helm is the source of truth in this project - do not mix
the two on the same object.

---

## 6. HPA and node scaling

The `ui` HPA is created by the chart (`autoscaling.enabled: true`), 2 to 5
replicas, CPU target 50% of a 200m request.

```bash
kubectl get hpa -n retail
kubectl top nodes
kubectl top pods -n retail
```

Generate load:

```bash
kubectl apply -f k8s/demo/namespace.yaml
kubectl apply -f k8s/demo/load-generator.yaml
kubectl scale deployment/load-generator -n demo --replicas=3
kubectl get hpa ui -n retail -w
```

Expect the replica count to climb towards 5 and CPU utilisation to approach 50%.
Stop the load and the count returns to 2:

```bash
kubectl scale deployment/load-generator -n demo --replicas=0
```

Node-level scaling story (for the defense): the HPA adds pods, pod CPU requests
raise node utilisation, the CloudWatch alarm on the node group fires, the Lambda
raises the node group's desired size (max 3). Verify with
`kubectl describe node | grep -A6 "Allocated resources"` before and during the
load. Keep a load run under about 10 minutes.

---

## 7. StatefulSet, PVC and data that survives a pod restart

```bash
kubectl get sts -n retail
kubectl get pods -n retail -l app.kubernetes.io/name=catalog
kubectl get pvc -n retail
kubectl get pv
kubectl describe pvc -n retail data-catalog-mysql-0 | grep -E "Status|Volume|StorageClass"
```

Write a marker row, delete the pod, and read it back:

```bash
PW=$(kubectl get secret catalog-db -n retail -o jsonpath='{.data.RETAIL_CATALOG_PERSISTENCE_PASSWORD}' | base64 -d)

kubectl exec -n retail catalog-mysql-0 -- \
  mysql -ucatalog -p"$PW" catalog -e \
  "INSERT INTO products (id, name, description, price) VALUES ('persistence-demo','Persistence demo','survives a pod delete',1);"

kubectl delete pod -n retail catalog-mysql-0
kubectl wait --for=condition=Ready pod/catalog-mysql-0 -n retail --timeout=180s

kubectl exec -n retail catalog-mysql-0 -- \
  mysql -ucatalog -p"$PW" catalog -e \
  "SELECT id, name FROM products WHERE id='persistence-demo';"
```

The row is still there and the PVC stayed `Bound` (same `VOLUME` name). Say the
honest limit out loud: this survives **pod** deletion, not `terraform destroy` -
the EBS volume and the node group go with the stack. Orders data is recreated the
same way by GORM/Flyway on the next session.

**Do not try to toggle `persistentVolume.enabled` on an existing release.**
`volumes` vs `volumeClaimTemplates` is an immutable StatefulSet field and
`helm upgrade` fails with `Forbidden`. Use the demo objects in section 8 for the
"data disappears" half of the story.

**Do not `helm uninstall catalog` while keeping data.** Helm deletes the
generated Secret but leaves the PVC; a reinstall generates a new password that no
longer matches the existing MySQL data directory. If you must reset, delete the
PVC as well:

```bash
helm uninstall catalog -n retail
kubectl delete pvc -n retail data-catalog-mysql-0
```

---

## 8. Non-persistent vs persistent (demo namespace)

```bash
kubectl apply -f k8s/demo/namespace.yaml
kubectl apply -f k8s/demo/replicaset.yaml
kubectl apply -f k8s/demo/persistence.yaml
```

Ephemeral pod (`emptyDir`):

```bash
kubectl exec -n demo demo-ephemeral -- sh -c 'echo hello > /data/file && cat /data/file'
kubectl delete pod -n demo demo-ephemeral
kubectl apply -f k8s/demo/persistence.yaml
kubectl exec -n demo demo-ephemeral -- ls /data      # empty again
```

Persistent StatefulSet (PVC):

```bash
kubectl exec -n demo demo-persistent-0 -- sh -c 'echo hello > /data/file && cat /data/file'
kubectl delete pod -n demo demo-persistent-0
kubectl wait --for=condition=Ready pod/demo-persistent-0 -n demo --timeout=180s
kubectl exec -n demo demo-persistent-0 -- cat /data/file   # still there
kubectl get pvc -n demo
```

EBS CSI fallback: if `data-catalog-mysql-0` or `data-demo-persistent-0` stays
`Pending` (driver has no permission to create volumes), use a node-local
provisioner instead of dropping persistence:

```bash
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.31/deploy/local-path-storage.yaml
kubectl get sc local-path

helm upgrade catalog src/catalog/chart -n retail --reuse-values \
  --set mysql.persistentVolume.storageClass=local-path --wait
helm upgrade orders src/orders/chart -n retail --reuse-values \
  --set postgresql.persistentVolume.storageClass=local-path --wait
```

The volume then lives on the node's own disk: it still survives pod deletion, but
not node replacement. State that limitation in the report.

---

## 9. Services

### 9.1 ClusterIP (service-to-service)

```bash
kubectl run -n retail netcheck --rm -it --image=public.ecr.aws/docker/library/busybox:1.36 \
  --restart=Never -- sh -c 'wget -qO- http://catalog:80/health && echo && wget -qO- http://checkout:80/health'
```

### 9.2 NodePort (demo namespace only)

```bash
kubectl apply -f k8s/demo/nodeport.yaml
kubectl get svc demo-nodeport -n demo          # 30080:port

NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
kubectl run -n demo nodeport-check --rm -it --image=public.ecr.aws/docker/library/busybox:1.36 \
  --restart=Never -- wget -qO- "http://$NODE_IP:30080"
```

The node security group is never opened to the internet: the port is exercised
from inside the cluster, which is exactly what the NodePort concept needs.

### 9.3 LoadBalancer (ui)

```bash
kubectl get svc ui -n retail -w
curl -I http://<EXTERNAL-NAME>
kubectl describe svc ui -n retail | grep -E "Type|LoadBalancer Ingress|Port"
```

Takes 2-5 minutes. If it stays `<pending>`, the cluster role cannot create a
classic load balancer: fall back to
`kubectl port-forward -n retail svc/ui 8080:80` (or a NodePort patch) and say so.
Do not add `nlb`/`alb` annotations: they need the AWS Load Balancer Controller.

### 9.4 Ingress (optional, only if a controller is installed)

The ui chart renders an Ingress when `ingress.enabled=true`:

```bash
helm upgrade ui src/ui/chart -n retail --reuse-values \
  --set ingress.enabled=true --set ingress.className=nginx --wait
kubectl get ingress -n retail
```

Without a controller the object exists but nothing answers on it, so keep it
disabled for the EKS demo unless you deliberately install ingress-nginx.

---

## 10. ConfigMap and Secret

```bash
kubectl get configmap -n retail
kubectl get configmap ui -n retail -o yaml
kubectl get secret -n retail
kubectl get secret catalog-db -n retail -o jsonpath='{.data.RETAIL_CATALOG_PERSISTENCE_PASSWORD}' | base64 -d; echo
```

Show that base64 is encoding, not encryption. Change a value and watch the pod
pick it up only after a restart:

```bash
kubectl set env deployment/catalog -n retail RETAIL_CATALOG_PERSISTENCE_DB_NAME=catalog
# no effect until the pods restart:
kubectl rollout restart deployment/catalog -n retail
kubectl rollout status deployment/catalog -n retail
```

`kubectl set env` is drift on a Helm-managed Deployment; the next
`helm upgrade`/`up.sh` puts the chart value back.

---

## 11. Monitoring and alerts

```bash
kubectl get pods -n monitoring
kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80
# http://localhost:3000  admin / $GRAFANA_ADMIN_PASSWORD (printed by up.sh)
kubectl get vmrule -n monitoring
kubectl get vmalert -n monitoring
```

The `shopops-workload-health` rule alerts on CrashLoopBackOff, Pending pods,
unschedulable pods, pods not ready and OOMKilled in `retail`. Prove one, e.g.:

```bash
kubectl run -n retail oom-demo --image=public.ecr.aws/docker/library/busybox:1.36 \
  --restart=Never -- sh -c 'x=""; while true; do x="$x$xxxxxxxxxx"; done'
kubectl delete pod -n retail oom-demo
```

---

## 12. Cleanup for the end of the session

```bash
kubectl delete namespace demo --ignore-not-found
helm uninstall ui catalog carts orders checkout -n retail --ignore-not-found
kubectl delete pvc -n retail --all
terraform -chdir=terraform/ephemeral destroy
```

`terraform destroy` removes the nodes, the EBS volumes and the gp3-backed data.

---

## 13. Evidence checklist

- [ ] `kubectl get all,ingress,pvc,hpa -n retail`
- [ ] `kubectl get nodes` and `kubectl describe node` with "Allocated resources"
- [ ] `kubectl describe pod` showing Liveness, Readiness, Startup
- [ ] Rolling update: `kubectl get rs -w`, `helm history`, `helm rollback`
- [ ] StatefulSet: marker row before/after pod delete, `pvc` and `pv` listing
- [ ] Demo: `emptyDir` data gone, `demo-persistent` data kept
- [ ] `kubectl get svc` with the LoadBalancer hostname and a `curl -I`
- [ ] NodePort requested from a pod inside the cluster
- [ ] `kubectl get secret` + the base64 explanation, ConfigMap restart demo
- [ ] `kubectl get hpa` under load, then back to 2 replicas
- [ ] Grafana screenshot with the retail namespace and the alert rule
