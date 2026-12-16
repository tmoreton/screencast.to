#!/usr/bin/env bash
# Exercise display geometry and zoom without launching the app or recording a screen.
set -euo pipefail

cd "$(dirname "$0")/.."

display_check_dir="$(mktemp -d "${TMPDIR:-/tmp}/screencast-displays.XXXXXX")"
trap 'rm -rf "$display_check_dir"' EXIT

xcrun swiftc \
    -swift-version 5 \
    -default-isolation MainActor \
    -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-macosx15.0" \
    -parse-as-library \
    screencast/Recording/{RecordingOptions,CaptureDisplay,CaptureWindow,MicrophoneMeter,RecordingLibrary,RecordingEngine}.swift \
    screencast/Zoom/Zoom.swift \
    screencast/RegionSelector/RegionSelector.swift \
    screencast/Controls/RecordingOverlayLayout.swift \
    tests/DisplayChecks.swift \
    -o "$display_check_dir/display-checks"

"$display_check_dir/display-checks"
