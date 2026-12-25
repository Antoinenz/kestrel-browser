#!/bin/sh
# Builds the app to use every day into build/release: a zip and update.json, which tells installed copies about it.
# GitHub runs this for every version tag (docs/14-releases.md). Set SIGN_IDENTITY to the name of the certificate, and
# SIGN_KEYCHAIN if it is not in the login keychain. Without them the app is signed ad hoc, which is only good for a try.
set -eu
cd "$(dirname "$0")"
version=$(sed -n 's/^MARKETING_VERSION = //p' Config/Version.xcconfig)
brand=$(sed -n 's/^BRAND = //p' Config/Name.xcconfig)
minimum=$(sed -n 's/^ *macOS: "\(.*\)"/\1/p' project.yml)
notes=$(awk -v v="$version" '$0 == "## " v {f=1; next} /^## / && f {exit} f' ../../CHANGELOG.md)
[ -n "$notes" ] || { echo "CHANGELOG.md says nothing about $version" >&2; exit 1; }

./core.sh
xcodegen --quiet
# Not the certificate from Local.xcconfig: Apple's has its owner's email address in it.
xcodebuild -project Browser.xcodeproj -scheme Browser -configuration Release -derivedDataPath build/release-work -quiet \
  CHANNEL=release CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
out=build/release
rm -rf "$out" && mkdir -p "$out"
app="$out/$brand.app"
cp -R "build/release-work/Build/Products/Release/$brand.app" "$app"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} -s "$SIGN_IDENTITY" "$app"
  codesign -d -r- "$app" 2>&1 | grep -q 'certificate' || { echo "signed without the certificate" >&2; exit 1; }
fi
codesign --verify --strict "$app"

zip="$brand-$version.zip"
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$out/$zip"
VERSION="$version" MINIMUM="$minimum" NOTES="$notes" SUM=$(shasum -a 256 "$out/$zip" | cut -d ' ' -f 1) \
FEED=$(plutil -extract UpdateFeed raw "$app/Contents/Info.plist") ZIP="$zip" python3 - > "$out/update.json" <<'PY'
import json, os
e = os.environ
json.dump({
    "version": e["VERSION"],
    # The feed always means the newest release. This names the one the checksum belongs to.
    "url": e["FEED"].replace("/latest/download", f"/download/v{e['VERSION']}") + "/" + e["ZIP"],
    "sha256": e["SUM"],
    "minimumSystem": e["MINIMUM"],
    "notes": e["NOTES"].strip(),
}, __import__("sys").stdout, indent=2, ensure_ascii=False)
PY
ls "$out"
