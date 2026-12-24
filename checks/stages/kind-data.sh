#!/usr/bin/env bash
# Data chart (Kafka with Strimzi, OpenSearch with its operator) becomes ready on kind: a real Kubernetes cluster (kind) inside Docker on this machine. No cloud account is involved.
# The cluster is this project's own (caseforge-checks-data) and is deleted when the stage ends, pass or fail.
set -euo pipefail
cd /work
KYVERNO_CHART=3.9.2
CERT_MANAGER_CHART=v1.21.3
EXTERNAL_SECRETS_CHART=2.15.0
STRIMZI_CHART=1.3.1
OPENSEARCH_OPERATOR_CHART=3.0.14
CLUSTER=caseforge-checks-data
source checks/stages/kind-lib.sh
diagnostics() {
kubectl get pods -A
kubectl -n cf-ci get kafka,kafkanodepool,kafkauser,opensearchclusters.opensearch.org,externalsecret,certificate -o wide || true
kubectl -n cf-ci describe pods | tail -150
kubectl -n opensearch-operator logs deploy/opensearch-operator --tail=80 || true
kubectl -n strimzi logs deploy/strimzi-cluster-operator --tail=80 || true
kubectl get events -A --sort-by=.lastTimestamp | tail -60
}
kind_up "$CLUSTER"
step "Operators, at the versions the platform add-ons pin"
set -euo pipefail
helm repo add jetstack https://charts.jetstack.io
helm repo add external-secrets https://charts.external-secrets.io
helm repo add strimzi https://strimzi.io/charts
helm repo add opensearch-operator https://opensearch-project.github.io/opensearch-k8s-operator
helm install cert-manager jetstack/cert-manager --version "$CERT_MANAGER_CHART" -n cert-manager --create-namespace \
  --set crds.enabled=true --wait --timeout 10m
helm install external-secrets external-secrets/external-secrets --version "$EXTERNAL_SECRETS_CHART" \
  -n external-secrets --create-namespace --wait --timeout 10m
helm install strimzi strimzi/strimzi-kafka-operator --version "$STRIMZI_CHART" -n strimzi --create-namespace \
  --set watchAnyNamespace=true --wait --timeout 10m
helm install opensearch-operator opensearch-operator/opensearch-operator --version "$OPENSEARCH_OPERATOR_CHART" \
  -n opensearch-operator --create-namespace --set legacyAPI.enabled=false --wait --timeout 10m

step "The stamp's data services, one node each"
set -euo pipefail
kubectl create namespace cf-ci
kubectl label namespace cf-ci caseforge.io/stamp=ci pod-security.kubernetes.io/enforce=baseline
# The operator's pod can be Ready before its admission webhook serves (its certificate mounts late), so
# wait for the webhook's endpoints, and install once more if a webhook call still raced it.
for _ in $(seq 1 30); do
  kubectl -n opensearch-operator get endpointslices -l kubernetes.io/service-name=opensearch-operator-webhook-service \
    -o jsonpath='{.items[*].endpoints[?(@.conditions.ready==true)].addresses[0]}' | grep -q . && break
  sleep 5
done
install_data() {
helm upgrade --install data deploy/helm/caseforge-data -n cf-ci \
  --set kafka.replicas=1 --set kafka.storageGi=5 --set kafka.resources.requests.memory=768Mi --set kafka.resources.limits.memory=768Mi \
  --set search.replicas=1 --set search.diskSize=5Gi --set search.resources.requests.memory=1Gi \
  --set search.resources.limits.memory=1280Mi --set search.jvm="-Xms512m -Xmx512m" \
  --set kafka.resources.requests.cpu=250m --set search.resources.requests.cpu=250m
}
install_data || { echo "Retrying the data chart once the webhook has settled"; sleep 20; install_data; }

step "Kafka is ready and its user exists"
set -euo pipefail
kubectl -n cf-ci wait kafka/kafka --for=condition=Ready --timeout=15m
kubectl -n cf-ci wait kafkauser --all --for=condition=Ready --timeout=5m

step "OpenSearch is ready and its user's secret was generated"
set -euo pipefail
for _ in $(seq 1 90); do
  phase="$(kubectl -n cf-ci get opensearchclusters.opensearch.org search -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  health="$(kubectl -n cf-ci get opensearchclusters.opensearch.org search -o jsonpath='{.status.health}' 2>/dev/null || true)"
  echo "phase=$phase health=$health"
  [ "$phase" = RUNNING ] && { [ "$health" = green ] || [ "$health" = yellow ]; } && break
  sleep 10
done
[ "$phase" = RUNNING ]
kubectl -n cf-ci wait externalsecret --all --for=condition=Ready --timeout=5m
kubectl -n cf-ci get secret search-user search-http-tls search-admin-tls
