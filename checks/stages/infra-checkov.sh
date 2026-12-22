#!/usr/bin/env bash
# Checkov security scan of the IaC (every skip in the code carries its reason).
set -euo pipefail
cd /work/infra
checkov -d . --framework terraform --skip-path .tofu --quiet --compact -o cli
