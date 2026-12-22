#!/usr/bin/env bash
# The application image builds and starts as the user Kubernetes runs the pods as.
set -euo pipefail
cd /work
name=caseforge-checks-app
net="${CHECKS_NETWORK:-caseforge-checks_default}"
trap 'docker rm -f "$name" > /dev/null 2>&1 || true' EXIT
docker build -t caseforge-checks-app:local .
docker rm -f "$name" > /dev/null 2>&1 || true
docker run -d --name "$name" --label io.caseforge.checks=run --network "$net" --user 10001:10001 caseforge-checks-app:local
for i in $(seq 1 120); do
  if curl -sf "http://$name:8000/api/tenants" > /dev/null; then echo "answered after $((i * 5)) s"; break; fi
  if [ "$(docker inspect -f '{{.State.Running}}' "$name")" != "true" ]; then docker logs "$name" | tail -60; echo "the app stopped"; exit 1; fi
  sleep 5
done
curl -sf "http://$name:8000/api/tenants" > /dev/null
test "$(docker exec "$name" id -u)" = "10001"
docker logs "$name" | tail -5
