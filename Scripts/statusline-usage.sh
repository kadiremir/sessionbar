#!/bin/sh
# Claude Code status line script that saves the subscription limits for Claude Menubar.
# Claude Code pipes session JSON to this script; when it carries "rate_limits" (5-hour and
# weekly usage), the JSON is saved where the menu bar app reads it.
#
# Enable it in ~/.claude/settings.json:
#   "statusLine": { "type": "command", "command": "/path/to/Scripts/statusline-usage.sh" }
# Already have a status line? Call this from yours instead, feeding it the same stdin.
set -eu
dir="$HOME/Library/Application Support/ClaudeMenubar"
input=$(cat)
case "$input" in
*'"rate_limits"'*)
    mkdir -p "$dir"
    printf '%s' "$input" > "$dir/usage.json.tmp" && mv "$dir/usage.json.tmp" "$dir/usage.json"
    ;;
esac
