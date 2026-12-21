#!/usr/bin/env bash
# The backend on real Postgres, Kafka, OpenSearch, Apache AGE, Temporal, OpenBao and the Azure and GCS emulators.
# Serial on purpose: these tests share one of each service.
set -euo pipefail
cd /work/backend
uv sync --frozen --quiet
for _ in $(seq 1 60); do curl -sf http://openbao:8200/v1/sys/health > /dev/null && break; sleep 1; done
curl -sf -X POST -H "X-Vault-Token: checks-only" -d '{"type":"transit"}' http://openbao:8200/v1/sys/mounts/transit > /dev/null || true
for host in azurite:10000 fakegcs:4443 kafka:9092 temporal:7233; do
  for _ in $(seq 1 60); do (echo > "/dev/tcp/${host%:*}/${host#*:}") 2>/dev/null && break; sleep 1; done
done
export TEST_POSTGRES_URL=postgresql+psycopg://caseforge:checks-only@postgres:5432/caseforge
export TEST_KAFKA_URL=kafka://kafka:9092
export TEST_OPENSEARCH_URL=opensearch://opensearch:9200
export TEST_AGE_URL=age://caseforge:checks-only@graph:5432/graph
export TEST_TEMPORAL_URL=temporal://temporal:7233
export TEST_TRANSIT_ADDR=http://openbao:8200 TEST_TRANSIT_TOKEN=checks-only
# Azurite's documented development account and key: public, emulator-only
export TEST_AZURE_STORAGE_CONNECTION_STRING="DefaultEndpointsProtocol=http;AccountName=devstoreaccount1;AccountKey=Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==;BlobEndpoint=http://azurite:10000/devstoreaccount1;"
export TEST_GCS_EMULATOR_URL=http://fakegcs:4443
uv run --frozen pytest -q tests/test_postgres.py tests/test_rls.py tests/test_keys.py tests/test_storage.py tests/test_cloudcheck.py \
  tests/test_kafka.py tests/test_opensearch.py tests/test_age.py tests/test_temporal.py
