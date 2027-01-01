#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build src/generated
python3 ../../tools/pulsec.py --namespace two_robot messages src/generated
blood build two_robot.main -o .build/two_robot
LOG_B=$(mktemp); LOG_A=$(mktemp)
FLESH_ROBOT_ID=2 FLESH_CONTROL_PORT=17461 FLESH_BULK_PORT=17462 \
    .build/two_robot robot-b --seconds 4 >"$LOG_B" 2>&1 &
B=$!
sleep 0.5
FLESH_ROBOT_ID=1 FLESH_CONTROL_PORT=17460 FLESH_BULK_PORT=17463 \
FLESH_PEERS="127.0.0.1:17461:17462" \
    .build/two_robot robot-a --seconds 3 >"$LOG_A" 2>&1 &
A=$!
wait "$A"; wait "$B"
grep -q 'result misses=0' "$LOG_B"
grep -Eq 'topic=cmd received=[1-9]' "$LOG_B"
grep -Eq 'topic=camera received=[1-9]' "$LOG_B"
echo "demo OK"
