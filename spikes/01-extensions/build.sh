#!/bin/sh
# Builds build/Spike1.app with an ad-hoc signature. No Xcode project needed.
set -eu
cd "$(dirname "$0")"
app=build/Spike1.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15.4 \
  Sources/*.swift -o "$app/Contents/MacOS/Spike1"
codesign --force --sign - "$app"
echo "built $app"
