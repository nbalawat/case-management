#!/usr/bin/env bash
# Every model change has a migration, and the migrations form one line.
set -euo pipefail
cd /work/backend
uv sync --frozen --quiet
uv run --frozen python -m app.migrate check
