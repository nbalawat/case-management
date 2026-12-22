#!/usr/bin/env bash
# The whole suite again, with every person's step through the API applied by a case workflow on a real Temporal server.
set -euo pipefail
cd /work/backend
uv sync --frozen --quiet
export TEST_WORKFLOW_ENGINE=temporal TEST_TEMPORAL_URL=temporal://temporal:7233 TEST_TEMPORAL_NAMESPACES=per_client
uv run --frozen pytest -q -rfE -n "${CHECKS_WORKERS:-6}" --dist loadfile --durations=15 --ignore=tests/test_temporal.py
