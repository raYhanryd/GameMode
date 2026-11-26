#!/bin/bash
# M4 gate harness (throwaway). Arms the app, opens/closes the menu 100 times, disables, and
# reports exact phys_footprint at each step.
set -uo pipefail
cd "$(dirname "$0")/.."
APP="dist/GameMode.app/Contents/MacOS/GameMode"
CLICK="spikes/bin/status_click"
PROBE="spikes/bin/rusage_probe"

fp() { "$PROBE" "$1" 1 2>/dev/null | sed -n 's/.*footprint=\([0-9]*\) bytes.*/\1/p'; }

defaults write local.gamemode gamingMode -bool true
defaults write local.gamemode networkEnabled -bool false

"$APP" >/tmp/gm_m4.log 2>&1 &
P=$!
echo "pid=$P"
sleep 15
echo "armed_15s=$(fp "$P")"
sleep 45
echo "armed_60s=$(fp "$P")"
echo "--- first open (defaults, 1 s settle)"
"$CLICK" "$P" rows 2>&1 | grep -E '^(row|    action|trusted|ax press|no )'
"$CLICK" escape
sleep 2
echo "after_first_open=$(fp "$P")"

echo "--- 100 open/close cycles"
start=$(date +%s)
for _ in $(seq 1 100); do
    "$CLICK" "$P" >/dev/null 2>&1
    sleep 0.5
    "$CLICK" escape
    sleep 0.2
done
echo "cycles_ms=$(( ($(date +%s) - start) * 1000 ))"
sleep 3
echo "after_100_cycles=$(fp "$P")"

echo "--- disable through the menu row"
"$CLICK" "$P" press "Gaming Mode" 2>&1 | grep -E '^(row pressed|row not found|no )'
sleep 5
echo "disabled_5s=$(fp "$P")"
sleep 5
echo "disabled_10s=$(fp "$P")"
echo "--- menu after disable"
"$CLICK" "$P" rows 2>&1 | grep -E '^(row|trusted|no )'
"$CLICK" escape

kill "$P" 2>/dev/null
wait "$P" 2>/dev/null
echo "done"
