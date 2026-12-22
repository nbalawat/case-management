#!/usr/bin/env bash
# The application chart lints and renders in every deployment mode, and refuses what it must refuse.
cd /work/deploy/helm/caseforge
set -euo pipefail
ARGS="--set existingSecret=caseforge-secrets --set storage.evidenceUrl=s3://bucket/evidence --set ingress.host=cases.example.com --set keys.transit.addr=https://openbao:8200"
helm lint . $ARGS
for mode in saas dedicated client-cloud air-gapped; do
  helm template stamp . -f modes/$mode.yaml $ARGS --set eventBus.url=kafka://kafka:9092 --set temporal.url=temporal://temporal:7233 > /tmp/$mode.yaml
  grep -c '^kind:' /tmp/$mode.yaml
done
# What the chart must refuse
refuse() { if helm template stamp . "$@" > /dev/null 2>&1; then echo "should have refused: $*"; exit 1; fi; }
refuse --set storage.evidenceUrl=s3://b/e --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set schemaOnMismatch=rebuild --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set auth.mode=demo --set ingress.enabled=true --set ingress.host=h --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set eventBus.url=broker:9092 --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set temporal.url=temporal:7233 --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set temporal.encryption=sometimes --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set temporal.keyVersion=0 --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set ingress.enabled=true --set keys.transit.addr=https://bao:8200
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e                                   # no key service
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set keys.provider=local --set keys.transit.addr=x
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set keys.provider=none
# Migrations: a hook job by default and pods that wait for it; without the job, pods migrate themselves
helm template stamp . $ARGS | grep -q 'helm.sh/hook: pre-install,pre-upgrade'
helm template stamp . $ARGS | grep -q 'MIGRATE_ON_START: "0"'
helm template stamp . $ARGS --set migrations.job=false | grep -q 'MIGRATE_ON_START: "1"'
if helm template stamp . $ARGS --set migrations.job=false | grep -q 'helm.sh/hook'; then echo "no hook expected"; exit 1; fi
# Offboarding bundles sit beside the documents unless placed elsewhere
helm template stamp . $ARGS | grep -q 'EXPORTS_URL: "s3://bucket/evidence-exports"'
helm template stamp . $ARGS --set storage.exportsUrl=s3://vault/exports | grep -q 'EXPORTS_URL: "s3://vault/exports"'
# AWS KMS as the key service: no Transit address needed, its settings reach the pods
helm template stamp . --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set keys.provider=aws-kms --set keys.awsKms.region=us-east-1 | grep -q 'KEY_PROVIDER: "aws-kms"'
helm template stamp . --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set keys.provider=aws-kms | grep -q 'KMS_ALIAS_PREFIX: "caseforge-client-"'
refuse --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set keys.provider=azure-kv
# And the least it must accept
helm template stamp . --set existingSecret=s --set storage.evidenceUrl=s3://b/e --set keys.transit.addr=https://bao:8200 > /dev/null
helm template demo . --set existingSecret=s --set demoTenants=true --set schemaOnMismatch=rebuild --set auth.mode=demo > /dev/null
