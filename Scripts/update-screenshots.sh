#!/bin/sh
# Re-render the README screenshots (docs/panel-dark.png, docs/panel-light.png) from the
# current source, using made-up sample data. Run this whenever the panel's layout changes.
set -eu
cd "$(dirname "$0")/.."
./build.sh
BIN="build/Sessionbar.app/Contents/MacOS/sessionbar"
"$BIN" --snapshot docs/panel-dark.png --sample
"$BIN" --snapshot docs/panel-light.png --sample --light
"$BIN" --snapshot docs/panel-signed-out.png --sample --signed-out
echo "Updated docs/panel-dark.png, docs/panel-light.png and docs/panel-signed-out.png"
