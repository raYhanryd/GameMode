#!/bin/bash
# Throwaway: does the footprint come back down after the menu closes and Gaming Mode is disabled?
set -uo pipefail
cd "$(dirname "$0")/.."
APP="dist/GameMode.app/Contents/MacOS/GameMode"
CLICK="spikes/bin/status_click"
PROBE="spikes/bin/rusage_probe"
fp() { "$PROBE" "$1" 1 2>/dev/null | sed -n 's/.*footprint=\([0-9]*\) bytes.*/\1/p'; }

defaults write local.gamemode gamingMode -bool true
defaults write local.gamemode networkEnabled -bool false

"$APP" >/tmp/gm_disable.log 2>&1 &
P=$!
echo "pid=$P"
sleep 60
echo "armed=$(fp "$P")"
"$CLICK" "$P" >/dev/null 2>&1   # open, no AX row walk
sleep 2
echo "menu_open=$(fp "$P")"
"$CLICK" escape
sleep 2
echo "closed_2s=$(fp "$P")"
sleep 10
echo "closed_12s=$(fp "$P")"
"$CLICK" "$P" press "Gaming Mode" 2>&1 | grep -E '^(row pressed|row not found)'
sleep 5
echo "disabled_5s=$(fp "$P")"
sleep 10
echo "disabled_15s=$(fp "$P")"
sleep 15
echo "disabled_30s=$(fp "$P")"
sleep 30
echo "disabled_60s=$(fp "$P")"
kill "$P" 2>/dev/null
wait "$P" 2>/dev/null
echo done
