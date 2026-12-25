#!/bin/sh
# Builds build/Spike5.app with an ad-hoc signature. No Xcode project needed.
set -eu
cd "$(dirname "$0")"
app=build/Spike5.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
cp -R TestExtension "$app/Contents/Resources/TestExtension"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15.4 \
  Sources/*.swift -o "$app/Contents/MacOS/Spike5"
codesign --force --sign - "$app"
echo "built $app"
