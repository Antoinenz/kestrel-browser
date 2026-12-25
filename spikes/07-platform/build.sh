#!/bin/sh
# Builds build/Spike7.app with an ad-hoc signature.
set -eu
cd "$(dirname "$0")"
app=build/Spike7.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
sed 's/spike4/spike7/g; s/Spike4/Spike7/g; s/Spike 4/Spike 7/g' ../04-memory/Info.plist > "$app/Contents/Info.plist"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15.4 Sources/*.swift -o "$app/Contents/MacOS/Spike7"
codesign --force --sign - "$app"
echo "built $app"
