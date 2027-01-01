#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p src/generated .build
python3 ../../tools/flesh_msgc.py --namespace minimal_node messages src/generated
blood build minimal_node.main -o .build/minimal_node
