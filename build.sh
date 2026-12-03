#!/bin/sh
# Build "Claude Menubar.app" from source.
#   ./build.sh            build into ./build
#   ./build.sh --install  also copy to ~/Applications and (re)launch it
set -eu

cd "$(dirname "$0")"
APP="build/Claude Menubar.app"
EXE="claude-macos-menubar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
swiftc -O Sources/*.swift -o "$APP/Contents/MacOS/$EXE"
codesign --force -s - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/Claude Menubar.app"
    pkill -x "$EXE" 2>/dev/null || true
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Installed and launched $DEST"
fi
