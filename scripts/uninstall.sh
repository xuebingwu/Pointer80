#!/bin/bash
set -euo pipefail

bundle_id=local.q80hold.app
domain="gui/$(id -u)"
agent="$HOME/Library/LaunchAgents/$bundle_id.plist"
app="$HOME/Applications/Pointer80.app"

if [[ -f "$agent" ]] &&
   [[ "$(plutil -extract ProgramArguments.0 raw "$agent")" == "$app/Contents/MacOS/Pointer80" ]]; then
    if launchctl print "$domain/$bundle_id" >/dev/null 2>&1; then
        launchctl bootout "$domain/$bundle_id"
    fi
    rm -f "$agent"
fi
pkill -u "$(id -u)" -x Pointer80 >/dev/null 2>&1 || true
rm -rf "$app"
echo "Pointer80 removed."
