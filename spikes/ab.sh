#!/bin/bash
# Throwaway A/B harness: interleaved ABBA so slow drift (memory pressure, warm caches)
# hits both configs equally instead of one block.
# usage: A_LABEL=base B_LABEL=var B_FLAGS="--no-image" ROUNDS=3 SETTLE=10 ab.sh
set -uo pipefail
cd "$(dirname "$0")/.."
APP="dist/GameMode.app/Contents/MacOS/GameMode"
A_APP=${A_APP:-$APP}
B_APP=${B_APP:-$APP}
rounds=${ROUNDS:-3}
settle=${SETTLE:-10}
A_LABEL=${A_LABEL:-A}
B_LABEL=${B_LABEL:-B}
A_FLAGS=${A_FLAGS:-}
B_FLAGS=${B_FLAGS:-}

run() {
    local label=$1
    local app=$2
    shift 2
    "$app" "$@" >/dev/null 2>&1 &
    local p=$!
    sleep "$settle"
    local fp
    fp=$(./spikes/bin/rusage_probe "$p" 1 2>/dev/null | sed -n 's/.*footprint=\([0-9]*\) bytes.*/\1/p')
    printf '%s %s\n' "$label" "${fp:-?}"
    kill "$p" 2>/dev/null
    wait "$p" 2>/dev/null
}

for _ in $(seq 1 "$rounds"); do
    run "$A_LABEL" "$A_APP" $A_FLAGS
    run "$B_LABEL" "$B_APP" $B_FLAGS
    run "$B_LABEL" "$B_APP" $B_FLAGS
    run "$A_LABEL" "$A_APP" $A_FLAGS
done
