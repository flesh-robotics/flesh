#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
blood build talker_listener.listener.main -o .build/listener
blood build talker_listener.talker.main -o .build/talker
LOG_L=$(mktemp); LOG_T=$(mktemp)
.build/listener --count 5 >"$LOG_L" 2>&1 &
L=$!
sleep 0.5
.build/talker --count 5 >"$LOG_T" 2>&1 &
T=$!
wait "$T"; wait "$L"
grep -q "I heard: Hello World: 1" "$LOG_L"
grep -q "I heard: Hello World: 5" "$LOG_L"
grep -q "Publishing: 'Hello World: 5'" "$LOG_T"
echo "talker/listener OK"
