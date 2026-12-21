#!/usr/bin/env bash
# Every chart lints and renders, every rendered object passes strict Kubernetes and CRD schemas, and Trivy finds no
# HIGH or CRITICAL misconfiguration in what they render.
set -euo pipefail
cd /work
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
deploy/scripts/crd-schemas.sh "$work/schemas"
RENDER_DIR="$work/rendered" deploy/scripts/check-charts.sh "$work/schemas"
trivy config --severity HIGH,CRITICAL --exit-code 1 --format table "$work/rendered"
