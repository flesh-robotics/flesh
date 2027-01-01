#!/usr/bin/env bash
# Build wrapper for the Flesh workspace.
#
# Regenerates every package's `.pulse` messages into `<package>/build/generated`
# with the Blood `pulsec` compiler, then runs the given `blood` command from the
# caller's working directory.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BLOOD="${BLOOD:-blood}"

usage() {
    echo "usage: ./build.sh <blood-command> [args...]" >&2
    echo "       ./build.sh all [blood-build-flags...]" >&2
    echo "  ./build.sh check                 blood check for the workspace" >&2
    echo "  ./build.sh test                  blood test for the workspace" >&2
    echo "  ./build.sh all                   build every executable target" >&2
    echo "  ./build.sh build <entry> -o OUT  build one entry" >&2
    echo "  ./build.sh run <entry> [-- args] run one entry" >&2
}

if [ "$#" -eq 0 ]; then
    usage
    exit 2
fi
if [ "$1" = "help" ] || [ "$1" = "--help" ] || [ "$1" = "-h" ]; then
    usage
    exit 0
fi

generate_messages() {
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
}

generate_messages

case "$1" in
    all)
        shift
        mkdir -p "$ROOT/examples/minimal_node/build" \
            "$ROOT/examples/talker_listener/build" \
            "$ROOT/examples/two_robot/build" \
            "$ROOT/bench/acceptance/flesh_workload/build"
        (
            cd "$ROOT"
            "$BLOOD" build minimal_node.main \
                -o examples/minimal_node/build/minimal_node "$@"
            "$BLOOD" build talker_listener.listener.main \
                -o examples/talker_listener/build/listener "$@"
            "$BLOOD" build talker_listener.talker.main \
                -o examples/talker_listener/build/talker "$@"
            "$BLOOD" build two_robot.main \
                -o examples/two_robot/build/two_robot "$@"
            "$BLOOD" build bench_flesh.main \
                -o bench/acceptance/flesh_workload/build/bench_flesh "$@"
        )
        ;;
    *)
        exec "$BLOOD" "$@"
        ;;
esac
