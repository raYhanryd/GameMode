#!/bin/bash
# Throwaway measurement harness for the RAM pass.
# usage: measure.sh <label> <runs> <settle-seconds> [app flags...]
# Reports exact phys_footprint bytes (proc_pid_rusage) and RSS, one line per run.
set -uo pipefail
cd "$(dirname "$0")/.."
APP="dist/GameMode.app/Contents/MacOS/GameMode"
label=$1 runs=$2 settle=$3
shift 3

echo "## $label ${*:-<no flags>}"
for i in $(seq 1 "$runs"); do
    "$APP" "$@" >/dev/null 2>&1 &
    P=$!
    sleep "$settle"
    fp=$(./spikes/bin/rusage_probe "$P" 1 2>/dev/null | sed -n 's/.*footprint=\([0-9]*\) bytes.*/\1/p')
    rss=$(ps -o rss= -p "$P" | tr -d ' ')
    echo "  run $i: footprint=${fp:-?} bytes  rss=${rss}KB"
    kill "$P" 2>/dev/null
    wait "$P" 2>/dev/null
done
