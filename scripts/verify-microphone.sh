#!/bin/bash
set -euo pipefail
app="${1:?Pass a signed Sift.app path}"
codesign --verify --strict "$app"
plutil -extract NSMicrophoneUsageDescription raw "$app/Contents/Info.plist" | grep -q '[^[:space:]]'
entitlements=$(codesign --display --entitlements - --xml "$app" 2>/dev/null)
if ! python3 -c 'import sys, plistlib
sys.exit(plistlib.loads(sys.stdin.buffer.read()).get("com.apple.security.device.audio-input") is not True)' <<<"$entitlements"; then
    echo "Sift is missing the audio input entitlement." >&2
    exit 1
fi
echo "Microphone usage description and signed audio-input entitlement present."
