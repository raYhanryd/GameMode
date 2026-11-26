#!/bin/bash
# M5 final measurements: 3 runs per state, 60 s settle, then a 60 s CPU window.
# CPU % is (cputime delta) / 60 s, read from ps -o time=.
set -uo pipefail
cd "$(dirname "$0")/.."
APP="dist/GameMode.app/Contents/MacOS/GameMode"
PROBE="spikes/bin/rusage_probe"
fp() { "$PROBE" "$1" 1 2>/dev/null | sed -n 's/.*footprint=\([0-9]*\) bytes.*/\1/p'; }
secs() { awk -F: '{ if (NF==3) print $1*3600+$2*60+$3; else print $1*60+$2 }' <<<"$1"; }

state() {
    local label=$1 gm=$2 net=$3
    defaults write local.gamemode gamingMode -bool "$gm"
    defaults write local.gamemode networkEnabled -bool "$net"
    echo "## $label (gamingMode=$gm networkEnabled=$net)"
    for run in 1 2 3; do
        "$APP" >/dev/null 2>&1 &
        local P=$!
        sleep 60
        local f1 t1; f1=$(fp "$P"); t1=$(ps -o time= -p "$P" | tr -d ' ')
        sleep 60
        local f2 t2 rss; f2=$(fp "$P"); t2=$(ps -o time= -p "$P" | tr -d ' '); rss=$(ps -o rss= -p "$P" | tr -d ' ')
        local cpu; cpu=$(awk -v a="$(secs "$t1")" -v b="$(secs "$t2")" 'BEGIN { printf "%.2f", (b-a)/60*100 }')
        echo "run $run footprint_60s=$f1 footprint_120s=$f2 cpu_60s_window=${cpu}% rss=${rss}KB"
        kill "$P" 2>/dev/null; wait "$P" 2>/dev/null
    done
}

state "idle: gaming off, latency off" false false
state "armed: gaming on, latency off (default)" true false
state "armed+latency: gaming on, latency on, 5 s" true true

defaults write local.gamemode gamingMode -bool true
defaults write local.gamemode networkEnabled -bool false
echo done
