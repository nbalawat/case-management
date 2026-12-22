#!/usr/bin/env bash
# The cloud machine command and its on-machine script: ShellCheck, and unit tests on Python 3.9 (macOS's own) and 3.12.
set -euo pipefail
cd /work
shellcheck infra/modules/common/machine-bootstrap/files/caseforge.sh
# As an ordinary user, the way the command runs on a laptop: some tests check what it refuses to do as root.
for py in 3.9 3.12; do
  echo "== Python $py"
  runuser -u checker -- env HOME=/home/checker UV_CACHE_DIR=/home/checker/.cache/uv UV_PYTHON_INSTALL_DIR=/home/checker/.python \
    UV_PROJECT_ENVIRONMENT= uv run --no-project --python "$py" python -m unittest discover -v -s infra/cloud/tests -t infra/cloud/tests
done
