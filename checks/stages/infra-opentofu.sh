#!/usr/bin/env bash
# OpenTofu format, the stamp contract on every cloud, validate every module and stack, tests against mocked providers.
set -euo pipefail
cd /work
mkdir -p "$TF_PLUGIN_CACHE_DIR"
tofu fmt -check -recursive -diff infra
python3 infra/contract/check.py
infra/bin/each.sh validate
infra/bin/each.sh test
