#!/bin/sh
# Builds the Rust core, its Swift bindings and build/Spike4.app with an ad-hoc signature.
set -eu
cd "$(dirname "$0")"
root=$(cd ../.. && pwd)
app=build/Spike4.app
gen=build/generated
export MACOSX_DEPLOYMENT_TARGET=15.4

cargo build --quiet --release --manifest-path "$root/Cargo.toml" -p browser-ffi --lib
rm -rf "$app" "$gen"
mkdir -p "$app/Contents/MacOS" "$gen"
(cd "$root" && cargo run --quiet -p browser-ffi --features bindgen --bin uniffi-bindgen -- \
  generate target/release/libbrowser_ffi.a --language swift --no-format --out-dir "spikes/04-memory/$gen")
cp "$gen"/*.modulemap "$gen/module.modulemap"
cp Info.plist "$app/Contents/Info.plist"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos15.4 \
  -I "$gen" "$root/target/release/libbrowser_ffi.a" -lsqlite3 \
  Sources/*.swift $(ls ../03-sleeping-tabs/Sources/*.swift | grep -v Checks.swift) "$gen"/*.swift -o "$app/Contents/MacOS/Spike4"
strip -x "$app/Contents/MacOS/Spike4"
codesign --force --sign - "$app"
echo "built $app"
