#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build src/generated
python3 ../../tools/pulsec.py --namespace talker_listener messages src/generated
blood build talker_listener.listener.main -o .build/listener
blood build talker_listener.talker.main -o .build/talker
LOG_L=$(mktemp); LOG_T=$(mktemp)
FLESH_ROBOT_ID=2 FLESH_CONTROL_PORT=17465 FLESH_BULK_PORT=17467 \
    .build/listener --count 5 >"$LOG_L" 2>&1 &
L=$!
sleep 0.5
FLESH_ROBOT_ID=1 FLESH_CONTROL_PORT=17464 FLESH_BULK_PORT=17466 \
FLESH_PEERS="127.0.0.1:17465:17467" \
    .build/talker --count 5 >"$LOG_T" 2>&1 &
T=$!
wait "$T"; wait "$L"
grep -q "I heard: Hello World: 1" "$LOG_L"
grep -q "I heard: Hello World: 5" "$LOG_L"
grep -q "Publishing: 'Hello World: 5'" "$LOG_T"
echo "talker/listener OK"
