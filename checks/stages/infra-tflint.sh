#!/usr/bin/env bash
# TFLint with the AWS, Azure and Google rulesets.
set -euo pipefail
cd /work/infra
tflint --init --config="$PWD/.tflint.hcl"
tflint --recursive --chdir=modules --config="$PWD/.tflint.hcl" --format compact
tflint --recursive --chdir=stacks --config="$PWD/.tflint.hcl" --format compact
