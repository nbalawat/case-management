#!/usr/bin/env bash
# The whole backend suite on SQLite, spread over the cores (pytest-xdist, one test file per worker).
set -euo pipefail
cd /work/backend
uv sync --frozen --quiet
uv run --frozen pytest -q -rfE -n "${CHECKS_WORKERS:-6}" --dist loadfile --durations=15
