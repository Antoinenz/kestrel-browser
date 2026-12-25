#!/bin/sh
# Builds the app for trying things out into build/. release.sh makes the one to use every day. Needs Xcode, Rust and XcodeGen (`brew install xcodegen`).
#   ./build.sh          the app to use
#   ./build.sh Debug    with checks (see Checks.swift)
set -eu
cd "$(dirname "$0")"
config=${1:-Release}
./core.sh
xcodegen --quiet
xcodebuild -project Browser.xcodeproj -scheme Browser -configuration "$config" -derivedDataPath build/work \
  -quiet CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" build
rm -rf "build/$config"
mkdir -p "build/$config"
cp -R "build/work/Build/Products/$config/"*.app "build/$config/"
ls -d "$PWD/build/$config/"*.app
