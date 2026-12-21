#!/usr/bin/env bash
# The cloud machine command and its on-machine script: ShellCheck, and unit tests on Python 3.9 (macOS's own) and 3.12.
set -euo pipefail
cd /work
shellcheck infra/modules/common/machine-bootstrap/files/caseforge.sh
for py in 3.9 3.12; do
  echo "== Python $py"
  uv run --no-project --python "$py" python -m unittest discover -v -s infra/cloud/tests -t infra/cloud/tests
done
