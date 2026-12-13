# Chart patches

Upstream charts are used as-is except for the four patches below. Each patch is
small, keeps the upstream formatting and is annotated in the template with a
`ShopOps patch P<n>` comment so an upstream bump shows exactly what to re-apply.

Charts are `retail-store-sample-*-chart` version **1.6.3**
(`src/<service>/chart`). Re-apply a patch only if the upstream release still has
the same gap.

| Patch | Files | Reason |
|---|---|---|
| P1 | `src/{ui,cart,orders,catalog,checkout}/chart/templates/deployment.yaml` | Upstream defines only a readiness probe; the rubric asks for liveness and readiness |
| P2 | `src/catalog/chart/templates/mysql-statefulset.yaml` | Hard-coded MySQL root password in a template |
| P3 | `src/catalog/chart/templates/mysql-statefulset.yaml`, `src/orders/chart/templates/postgresql-statefulset.yaml`, `src/checkout/chart/templates/redis-deployment.yaml` | Database and Redis containers had no CPU/memory requests, so they were the first to be evicted and the node budget was unpredictable |
| P4 | `src/checkout/chart/templates/redis-deployment.yaml` | The Redis container had no probes at all |

---

## P1 - liveness (and startup) probes on the five application Deployments

**Files:** all five `templates/deployment.yaml`.

**Java services** (ui, carts, orders) use the Actuator liveness group, which
Spring Boot enables automatically inside Kubernetes. A `startupProbe` covers
slow JVM start (the pods run with `MaxRAMPercentage=75` of a 512Mi limit), so a
slow start cannot be mistaken for a dead process.

```yaml
# after the existing readinessProbe
          startupProbe:
            httpGet:
              path: /actuator/health/liveness
              port: 8080
            periodSeconds: 5
            failureThreshold: 30
          livenessProbe:
            httpGet:
              path: /actuator/health/liveness
              port: 8080
            initialDelaySeconds: 60
            periodSeconds: 10
            failureThreshold: 3
```

**catalog (Go) and checkout (Node)** expose `/health` (verified in
`catalog/main.go` and `checkout/src/app.controller.ts`). They start fast, so a
plain liveness probe is enough:

```yaml
          livenessProbe:
            httpGet:
              path: /health
              port: 8080
            initialDelaySeconds: 10
            periodSeconds: 10
            failureThreshold: 3
```

**Checks**

```bash
helm template ui src/ui/chart -f k8s/values/ui.yaml | grep -A3 livenessProbe
helm template catalog src/catalog/chart -f k8s/values/catalog.yaml | grep -c livenessProbe
kubectl describe pod -n retail -l app.kubernetes.io/name=ui | grep -E "Liveness|Readiness|Startup"
```

---

## P2 - no password in the MySQL StatefulSet template

**File:** `src/catalog/chart/templates/mysql-statefulset.yaml`.

Before:

```yaml
            - name: MYSQL_ROOT_PASSWORD
              value: my-secret-pw
```

After:

```yaml
            - name: MYSQL_ROOT_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: {{ .Values.app.persistence.secret.name }}
                  key: RETAIL_CATALOG_PERSISTENCE_PASSWORD
```

The key already exists in the Secret the chart generates
(`catalog/templates/secret.yaml`, only when `provider: mysql`) and is the same
one the `catalog` user gets, so there is one generated password per release and
nothing secret is stored in Git.

**Checks**

```bash
grep -rn "my-secret-pw" src/ || echo "clean"
helm template catalog src/catalog/chart -f k8s/values/catalog.yaml | grep -B2 -A3 MYSQL_ROOT_PASSWORD
```

---

## P3 - resources for MySQL, PostgreSQL and Redis

**Files:** the two StatefulSets and `checkout/chart/templates/redis-deployment.yaml`.

```yaml
          {{- with .Values.mysql.resources }}
          resources:
            {{- toYaml . | nindent 12 }}
          {{- end }}
```

(the same for `postgresql.resources` and `redis.resources`). Values live in
`k8s/values/{catalog,orders,checkout}.yaml`. `with` keeps the render valid for
anyone who installs the chart without our values file.

**Checks**

```bash
helm template catalog src/catalog/chart -f k8s/values/catalog.yaml | grep -A6 "name: mysql"
helm template orders src/orders/chart -f k8s/values/orders.yaml | grep -A4 "resources:"
helm template checkout src/checkout/chart -f k8s/values/checkout.yaml | grep -A4 "resources:"
```

---

## P4 - probes for Redis

**File:** `src/checkout/chart/templates/redis-deployment.yaml`.

```yaml
          readinessProbe:
            exec:
              command: [redis-cli, ping]
            initialDelaySeconds: 5
            periodSeconds: 10
          livenessProbe:
            exec:
              command: [redis-cli, ping]
            initialDelaySeconds: 15
            periodSeconds: 20
            failureThreshold: 3
```

`redis:6.0-alpine` ships `redis-cli`, so no extra image is needed.

**Check**

```bash
helm template checkout src/checkout/chart -f k8s/values/checkout.yaml | grep -c redis-cli
```

---

## Diff size

`git diff --stat -- src/*/chart` after applying all four patches:

```
 src/cart/chart/templates/deployment.yaml            | 14 ++++++++++++++
 src/catalog/chart/templates/deployment.yaml          |  8 ++++++++
 src/catalog/chart/templates/mysql-statefulset.yaml   | 12 +++++++++++-
 src/checkout/chart/templates/deployment.yaml         |  8 ++++++++
 src/checkout/chart/templates/redis-deployment.yaml   | 21 +++++++++++++++++++++
 src/orders/chart/templates/deployment.yaml           | 14 ++++++++++++++
 src/orders/chart/templates/postgresql-statefulset.yaml | 5 +++++
 src/ui/chart/templates/deployment.yaml               | 14 ++++++++++++++
 8 files changed, 95 insertions(+), 1 deletion(-)
```

## Applying the patches as their own commit

The fork already has unrelated working-tree changes. Commit only the charts so
the patch set stays reviewable:

```bash
git add src/ui/chart src/cart/chart src/catalog/chart src/orders/chart src/checkout/chart k8s docs/decisions
git commit -m "feat(k8s): helm values, probes, db resources and password patch"
```
