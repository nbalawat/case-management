#!/usr/bin/env bash
# The Flink image builds with the name-matching function where Flink loads it from, and the function answers.
set -euo pipefail
cd /work
docker build -t caseforge-checks-flink:local deploy/flink
docker run --rm --label io.caseforge.checks=run caseforge-checks-flink:local bash -c 'ls -l /opt/flink/lib/caseforge-udf.jar /opt/flink/lib/flink-sql-connector-kafka-*.jar'
answer=$(printf 'ratio\tDarya Shiping Lines\tDarya Shipping Lines\n' | docker run --rm -i --label io.caseforge.checks=run caseforge-checks-flink:local java -cp '/opt/flink/lib/*' caseforge.Check)
echo "$answer"
test "$answer" = "0.9743589743589743"
