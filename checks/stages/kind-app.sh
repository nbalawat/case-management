#!/usr/bin/env bash
# Application chart installs and upgrades on kind under enforced policies: a real Kubernetes cluster (kind) inside Docker on this machine. No cloud account is involved.
# The cluster is this project's own (caseforge-checks-app) and is deleted when the stage ends, pass or fail.
set -euo pipefail
cd /work
KYVERNO_CHART=3.9.2
CERT_MANAGER_CHART=v1.21.3
EXTERNAL_SECRETS_CHART=2.15.0
STRIMZI_CHART=1.3.1
OPENSEARCH_OPERATOR_CHART=3.0.14
CLUSTER=caseforge-checks-app
source checks/stages/kind-lib.sh
diagnostics() {
kubectl get pods -A
kubectl -n cf-ci describe pods | tail -120
kubectl -n cf-ci logs -l app.kubernetes.io/instance=acme --all-containers --tail=80 || true
kubectl get events -A --sort-by=.lastTimestamp | tail -60
}
kind_up "$CLUSTER"
step "Build the image and load it into the cluster"
docker build -t caseforge-checks-app:local .
kind load docker-image caseforge-checks-app:local --name "$CLUSTER"
step "Kyverno and the caseforge policies, enforced"
set -euo pipefail
helm repo add kyverno https://kyverno.github.io/kyverno
helm install kyverno kyverno/kyverno --version "$KYVERNO_CHART" -n kyverno --create-namespace --wait --timeout 10m \
  --set admissionController.replicas=1 --set backgroundController.replicas=1 \
  --set cleanupController.replicas=1 --set reportsController.replicas=1
# --wait returns once the pods run, but the admission webhook only answers after it has made its TLS
# certificate. Installing policies before then fails with "connection refused" on Kyverno's own webhook,
# so wait until a server-side dry run of the policies passes through the webhook.
helm template policies deploy/helm/caseforge-policies --set podSecurity.action=Enforce > /tmp/policies.yaml
for i in $(seq 1 36); do
  if kubectl apply --dry-run=server -f /tmp/policies.yaml > /dev/null 2>&1; then break; fi
  [ "$i" = 36 ] && { kubectl apply --dry-run=server -f /tmp/policies.yaml; exit 1; }
  sleep 5
done
helm install policies deploy/helm/caseforge-policies --wait --set podSecurity.action=Enforce
kubectl wait --for=condition=Ready clusterpolicy --all --timeout=5m

step "Postgres for the stamp (a stand-in for the managed database)"
set -euo pipefail
kubectl create namespace db
kubectl -n db create secret generic pg --from-literal=password="$(openssl rand -hex 24)"
kubectl -n db apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: postgres}
spec:
  selector: {matchLabels: {app: postgres}}
  template:
    metadata: {labels: {app: postgres}}
    spec:
      containers:
        - name: postgres
          image: postgres:17-alpine
          env:
            - {name: POSTGRES_USER, value: caseforge}
            - {name: POSTGRES_DB, value: caseforge}
            - name: POSTGRES_PASSWORD
              valueFrom: {secretKeyRef: {name: pg, key: password}}
          ports: [{containerPort: 5432}]
          readinessProbe: {exec: {command: [pg_isready, -U, caseforge]}, periodSeconds: 3}
---
apiVersion: v1
kind: Service
metadata: {name: postgres}
spec: {selector: {app: postgres}, ports: [{port: 5432}]}
EOF
kubectl -n db rollout status deploy/postgres --timeout=5m

step "The stamp namespace, held to the restricted standard, and its secret"
set -euo pipefail
kubectl create namespace cf-ci
kubectl label namespace cf-ci caseforge.io/stamp=ci \
  pod-security.kubernetes.io/enforce=restricted pod-security.kubernetes.io/enforce-version=latest
password="$(kubectl -n db get secret pg -o jsonpath='{.data.password}' | base64 -d)"
kubectl -n cf-ci create secret generic caseforge-secrets \
  --from-literal=DATABASE_URL="postgresql+psycopg://caseforge:${password}@postgres.db.svc:5432/caseforge"

step "Install (dedicated mode, demo tenants, no ingress)"
set -euo pipefail
helm install acme deploy/helm/caseforge -n cf-ci -f deploy/helm/caseforge/modes/dedicated.yaml \
  --set image.repository=caseforge-checks-app --set image.tag=local --set image.pullPolicy=Never \
  --set existingSecret=caseforge-secrets --set demoTenants=true --set auth.mode=demo \
  --set ingress.enabled=false --set networkPolicy.enabled=false --set api.replicas=1 \
  --wait --timeout 15m
kubectl -n cf-ci get pods,jobs

step "The API answers"
set -euo pipefail
svc="$(kubectl -n cf-ci get svc -l app.kubernetes.io/instance=acme -o jsonpath='{.items[0].metadata.name}')"
kubectl -n cf-ci port-forward "svc/$svc" 8000:"$(kubectl -n cf-ci get svc "$svc" -o jsonpath='{.spec.ports[0].port}')" &
for _ in $(seq 1 30); do curl -sf http://localhost:8000/api/tenants > /tmp/tenants.json && break; sleep 2; done
python3 -c "import json; t = json.load(open('/tmp/tenants.json')); print(len(t), 'tenants'); assert t"

step "Upgrade runs the migration hook again and stays healthy"
set -euo pipefail
helm upgrade acme deploy/helm/caseforge -n cf-ci --reuse-values --set api.replicas=2 --wait --timeout 10m
kubectl -n cf-ci get pods

step "Nothing was blocked or reported by the policies"
set -euo pipefail
kubectl get events -n cf-ci --field-selector reason=PolicyViolation -o name | tee /tmp/violations
test ! -s /tmp/violations
