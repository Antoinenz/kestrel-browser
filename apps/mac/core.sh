#!/bin/sh
# Builds the Rust core and its Swift bindings into Core/Generated. Xcode runs this before each build.
set -eu
cd "$(dirname "$0")"
root=$(cd ../.. && pwd)
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH" MACOSX_DEPLOYMENT_TARGET=15.4
# Xcode's own settings would confuse the programs that cargo builds for itself.
unset SDKROOT CC CXX LD LIBRARY_PATH || true

cargo build --quiet --release --manifest-path "$root/Cargo.toml" -p browser-ffi --lib
new=$(mktemp -d)
trap 'rm -rf "$new"' EXIT
(cd "$root" && cargo run --quiet -p browser-ffi --features bindgen --bin uniffi-bindgen -- \
  generate target/release/libbrowser_ffi.a --language swift --no-format --out-dir "$new")
mkdir -p Core/Generated
cat "$new"/*.modulemap > "$new/module.modulemap"
# Files that did not change keep their date, so Xcode does not compile them again.
for file in browser_ffi.swift browser_ffiFFI.h module.modulemap; do
  cmp -s "$new/$file" "Core/Generated/$file" || cp "$new/$file" "Core/Generated/$file"
done
