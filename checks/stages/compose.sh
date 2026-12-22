#!/usr/bin/env bash
# The demo's Compose file is valid with every profile.
set -euo pipefail
cd /work
docker compose --profile backbone --profile cdc --profile search --profile graph --profile durable --profile streaming config -q
