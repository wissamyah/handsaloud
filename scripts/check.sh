#!/bin/bash
# Tries what unit tests cannot reach: screen capture, private mode, the live view, schedules, the
# connection for other AI tools and the place of the orb. Uses a practice window, a stand-in model and throwaway settings.
# Your terminal needs the Screen Recording permission. Nothing is clicked, and nothing leaves this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

out="$PWD/build/check" app="$PWD/build/check/Practice.app" pids=()
rm -rf "$out"
mkdir -p "$app/Contents/MacOS"
finish() { for pid in ${pids[@]+"${pids[@]}"}; do kill "$pid" 2>/dev/null || true; done; }
trap finish EXIT

swift build
swiftc -swift-version 5 scripts/practice-app.swift -o "$app/Contents/MacOS/Practice"
plutil -create xml1 "$app/Contents/Info.plist"
for pair in "CFBundleIdentifier app.handsaloud.practice" "CFBundleName Practice" "CFBundleExecutable Practice" "CFBundlePackageType APPL"; do
    plutil -insert "${pair%% *}" -string "${pair#* }" "$app/Contents/Info.plist"
done
codesign --force --sign - "$app" 2>/dev/null

cat > "$out/check.env" <<'SETTINGS'
OPENROUTER_API_KEY=mock
HANDSALOUD_BASE_URL=http://127.0.0.1:8787/api/v1
HANDSALOUD_VOICE=off
HANDSALOUD_CONVERSATION=false
HANDSALOUD_VISION=always
HANDSALOUD_TOOLS=true
HANDSALOUD_PRIVATE_APP=app.handsaloud.practice
SETTINGS
python3 -u scripts/mock-openrouter.py > "$out/model.txt" 2>&1 &
pids+=($!)
HANDSALOUD_ENV_FILE="$out/check.env" .build/debug/Handsaloud --check "$app" "$out" 2> "$out/errors.txt" &
check=$!
pids+=("$check")
(sleep 110; kill "$check" 2>/dev/null) &
pids+=($!)
wait "$check"
