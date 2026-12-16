#!/usr/bin/env bash
# Exercise persistent capture settings and shortcut conflicts without recording or taking over keys.
set -euo pipefail

cd "$(dirname "$0")/.."

settings_check_dir="$(mktemp -d "${TMPDIR:-/tmp}/screencast-settings.XXXXXX")"
trap 'rm -rf "$settings_check_dir"' EXIT

xcrun swiftc \
    -swift-version 5 \
    -default-isolation MainActor \
    -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-macosx15.0" \
    -parse-as-library \
    screencast/Recording/RecordingOptions.swift \
    screencast/{GlobalHotkey,RecordingSettings,RecordingSettingsView}.swift \
    tests/RecordingSettingsChecks.swift \
    -o "$settings_check_dir/settings-checks"

"$settings_check_dir/settings-checks"
