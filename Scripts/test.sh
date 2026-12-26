#!/bin/sh
# Build, run the self-test, then check the live usage figures are stable: two independent
# reads a few seconds apart must agree for every app (limits only move by a point or two
# in that time). Plays a sound when everything passes.
#
# The comparison with what the Claude and ChatGPT apps themselves display has to be done
# by eye (or by an agent reading the apps' usage screens): there is no other source of truth.
set -eu
cd "$(dirname "$0")/.."
./build.sh >/dev/null
BIN="build/Sessionbar.app/Contents/MacOS/sessionbar"

"$BIN" --self-test

first=$("$BIN" --print | grep ' usage: ' || true)
sleep 5
second=$("$BIN" --print | grep ' usage: ' || true)
echo "$second"
[ -n "$second" ] || { echo "FAIL  no live usage figures were read"; exit 1; }
if echo "$second" | grep -q unavailable; then echo "FAIL  an app's figures are unavailable"; exit 1; fi

fail=0
for app in Claude ChatGPT; do
    a=$(echo "$first" | grep "^$app usage" | sed -E 's/.*5h ([0-9.]+)% left, week ([0-9.]+)% left.*/\1 \2/')
    b=$(echo "$second" | grep "^$app usage" | sed -E 's/.*5h ([0-9.]+)% left, week ([0-9.]+)% left.*/\1 \2/')
    [ -n "$b" ] || continue   # app switched off or not installed
    ok=$(echo "$a $b" | awk '{ d1=$1-$3; d2=$2-$4; if (d1<0) d1=-d1; if (d2<0) d2=-d2; print (d1<=2 && d2<=2) ? 1 : 0 }')
    if [ "$ok" = 1 ]; then echo "ok    $app: two live reads agree ($b)"; else echo "FAIL  $app: reads differ ($a vs $b)"; fail=1; fi
done
[ "$fail" = 0 ] || exit 1
# The real panel: open it, check what it shows, drive the keyboard and switches, close it.
"$BIN" --verify-panel

afplay /System/Library/Sounds/Glass.aiff 2>/dev/null || true
echo "All checks passed"
