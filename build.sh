#!/bin/bash
# Builds build/mac-stack.app from source. No downloads, no dependencies beyond Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/mac-stack.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"

swiftc -O -swift-version 5 \
  -framework Cocoa -framework ApplicationServices -framework Carbon \
  Sources/*.swift -o "$APP/Contents/MacOS/mac-stack"

# Ad-hoc signature (local only) WITH hardened runtime (-o runtime).
# Hardened runtime makes dyld ignore DYLD_INSERT_LIBRARIES and refuse unsigned libraries,
# so other code cannot be injected into this process and ride on its Accessibility grant.
# macOS ties the Accessibility grant to this signature, so after every rebuild you must
# re-enable mac-stack in Privacy & Security → Accessibility.
codesign --force --sign - --options runtime --identifier local.mac-stack "$APP"
codesign --verify --strict "$APP"
SIGINFO="$(codesign -dv "$APP" 2>&1)"
[[ "$SIGINFO" == *"runtime"* ]] || { echo "ERROR: hardened runtime missing" >&2; exit 1; }

echo "Built $APP"
