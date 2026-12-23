#!/usr/bin/env bash
# The backend on real Postgres, Kafka, OpenSearch, Apache AGE, Temporal, OpenBao and the Azure and GCS emulators.
# Serial on purpose: these tests share one of each service.
# Kafka and OpenSearch are the Mac's shared ones when run.py finds them (CHECKS_KAFKA, CHECKS_OPENSEARCH). Every test
# there uses names of its own and removes them; sweep_shared.py removes what an interrupted run left behind.
set -euo pipefail
cd /work/backend
KAFKA=${CHECKS_KAFKA:-checks-kafka:9092} OPENSEARCH=${CHECKS_OPENSEARCH:-checks-opensearch:9200}
uv sync --frozen --quiet
for _ in $(seq 1 60); do curl -sf http://openbao:8200/v1/sys/health > /dev/null && break; sleep 1; done
curl -sf -X POST -H "X-Vault-Token: checks-only" -d '{"type":"transit"}' http://openbao:8200/v1/sys/mounts/transit > /dev/null || true
for host in azurite:10000 fakegcs:4443 "$KAFKA" "$OPENSEARCH" checks-temporal:7233; do
  for _ in $(seq 1 60); do (echo > "/dev/tcp/${host%:*}/${host#*:}") 2>/dev/null && break; sleep 1; done
done
uv run --frozen python /work/checks/sweep_shared.py "$KAFKA" "$OPENSEARCH"
trap 'uv run --frozen python /work/checks/sweep_shared.py "$KAFKA" "$OPENSEARCH"' EXIT
export TEST_POSTGRES_URL=postgresql+psycopg://caseforge:checks-only@checks-postgres:5432/caseforge
export TEST_KAFKA_URL="kafka://$KAFKA"
export TEST_OPENSEARCH_URL="opensearch://$OPENSEARCH"
export TEST_AGE_URL=age://caseforge:checks-only@checks-graph:5432/graph
export TEST_TEMPORAL_URL=temporal://checks-temporal:7233
export TEST_TRANSIT_ADDR=http://openbao:8200 TEST_TRANSIT_TOKEN=checks-only
# Azurite's documented development account and key: public, emulator-only
export TEST_AZURE_STORAGE_CONNECTION_STRING="DefaultEndpointsProtocol=http;AccountName=devstoreaccount1;AccountKey=Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==;BlobEndpoint=http://azurite:10000/devstoreaccount1;"
export TEST_GCS_EMULATOR_URL=http://fakegcs:4443
uv run --frozen pytest -q tests/test_postgres.py tests/test_rls.py tests/test_keys.py tests/test_storage.py tests/test_cloudcheck.py \
  tests/test_kafka.py tests/test_opensearch.py tests/test_age.py tests/test_temporal.py
