#!/usr/bin/env bash
# Build wrapper for the Flesh workspace.
#
# Regenerates every package's `.pulse` messages into `<package>/build/generated`
# with the Blood `pulsec` compiler, then runs the given `blood` command from the
# caller's working directory.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BLOOD="${BLOOD:-blood}"

if [ "$#" -eq 0 ]; then
    echo "usage: ./build.sh <blood-command> [args...]" >&2
    echo "  e.g. ./build.sh check" >&2
    echo "       ./build.sh test" >&2
    echo "       ./build.sh build minimal_node.main -o examples/minimal_node/build/minimal_node" >&2
    echo "       ./build.sh run talker_listener.listener.main" >&2
    exit 2
fi

shopt -s nullglob
while IFS= read -r msgdir; do
    pulses=("$msgdir"/*.pulse)
    if [ "${#pulses[@]}" -eq 0 ]; then
        continue
    fi
    pkgdir="$(dirname "$msgdir")"
    ns=""
    if [ -f "$pkgdir/package.blood" ]; then
        ns="$(sed -n 's/^[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' "$pkgdir/package.blood" | head -n 1)"
    fi
    if [ -z "$ns" ]; then
        ns="$(basename "$pkgdir")"
    fi
    out="$pkgdir/build/generated"
    rm -rf "$out"
    "$BLOOD" run "$ROOT/tools/pulsec.blood" -- --namespace "$ns" "$msgdir" "$out"
done < <(find "$ROOT" -type d -name messages \
    -not -path '*/.git/*' \
    -not -path '*/build/*' \
    -not -path '*/.build/*' | sort)

exec "$BLOOD" "$@"
