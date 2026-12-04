#!/bin/bash
set -euo pipefail

# Keep the original identifier so upgrades replace the existing login job.
bundle_id=local.q80hold.app
domain="gui/$(id -u)"
applications="$HOME/Applications"
agents="$HOME/Library/LaunchAgents"
app="$applications/Pointer80.app"
legacy_app="$applications/Q80Hold.app"
agent="$agents/$bundle_id.plist"
package="$(cd "$(dirname "$0")" && pwd)"

mkdir -p "$applications" "$agents"
stage="$(mktemp -d "$applications/.Pointer80.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

ditto "$package/Pointer80.app" "$stage/Pointer80.app"
codesign --verify --strict "$stage/Pointer80.app"
plutil -create xml1 "$stage/agent.plist"
plutil -insert Label -string "$bundle_id" "$stage/agent.plist"
plutil -insert ProgramArguments -json '[]' "$stage/agent.plist"
plutil -insert ProgramArguments.0 -string "$app/Contents/MacOS/Pointer80" "$stage/agent.plist"
plutil -insert RunAtLoad -bool true "$stage/agent.plist"
if [[ -f "$agent" ]]; then
    cp -p "$agent" "$stage/previous-agent.plist"
fi

if launchctl print "$domain/$bundle_id" >/dev/null 2>&1; then
    launchctl bootout "$domain/$bundle_id"
fi
pkill -u "$(id -u)" -x 'Q80Hold|Pointer80' >/dev/null 2>&1 || true

if [[ -e "$app" ]]; then
    mv "$app" "$stage/previous.app"
fi

# Chain the installation so a failed file operation cannot start the job.
if mv "$stage/Pointer80.app" "$app" &&
   install -m 644 "$stage/agent.plist" "$agent" &&
   launchctl bootstrap "$domain" "$agent"; then
    if [[ -d "$legacy_app" ]]; then
        backup_dir="$HOME/Library/Application Support/Pointer80"
        mkdir -p "$backup_dir"
        backup="$(mktemp -d "$backup_dir/Previous Q80Hold.XXXXXX")"
        mv "$legacy_app" "$backup/"
        echo "Previous Q80Hold app saved in $backup."
    fi
else
    mv "$app" "$stage/failed.app" 2>/dev/null || true
    if [[ -d "$stage/previous.app" ]]; then
        mv "$stage/previous.app" "$app"
    fi
    if [[ -f "$stage/previous-agent.plist" ]]; then
        install -m 644 "$stage/previous-agent.plist" "$agent"
        launchctl bootstrap "$domain" "$agent" || true
    else
        rm -f "$agent"
    fi
    echo "Pointer80 could not be installed or registered at login." >&2
    exit 1
fi

echo "Installed $app and enabled launch at login."
echo "Look for P80 in the menu bar. See README.txt for macOS permissions."
