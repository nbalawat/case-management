#!/usr/bin/env bash
# Frontend lint, unit tests and build.
set -euo pipefail
cd /work/frontend
npm ci --no-audit --no-fund
npm run lint --if-present
npm test --if-present
npm run build
