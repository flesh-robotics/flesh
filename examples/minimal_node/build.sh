#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
../../build.sh build minimal_node.main -o build/minimal_node
