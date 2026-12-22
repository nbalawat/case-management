#!/usr/bin/env bash
# Every backend test that does not drive the whole seeded application over HTTP (tests using the `client` fixture are
# marked `app` automatically in tests/conftest.py and run in the full suite).
set -euo pipefail
cd /work/backend
uv sync --frozen --quiet
uv run --frozen pytest -q -rfE -n "${CHECKS_WORKERS:-6}" --dist loadfile --durations=15 -m "not app"
