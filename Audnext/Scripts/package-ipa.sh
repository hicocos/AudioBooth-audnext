#!/bin/bash
# Build the iPhoneOS app without provisioning. Sign it with your own Apple
# development identity before installing on an iPhone.
set -euo pipefail

cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/audnext-ipa.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
out="$PWD/Audnext/build"
mkdir -p "$out" "$work/Payload"

xcodebuild -quiet -workspace Audnext.xcworkspace -scheme Audnext \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  ONLY_ACTIVE_ARCH=NO build

app="$work/DerivedData/Build/Products/Release-iphoneos/Audnext.app"
plist="$app/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :DTPlatformName' "$plist")" = iphoneos ]]
[[ -x "$app/Audnext" && -s "$app/Assets.car" && -s "$app/PrivacyInfo.xcprivacy" ]]
[[ -s "$app/Verification.html" && -s "$app/MPL-2.0.txt" ]]
[[ -s "$app/CHANGELOG.md" ]]
cmp -s "$app/CHANGELOG.md" Audnext/CHANGELOG.md
grep -Fq "## ${version}（" "$app/CHANGELOG.md"
[[ ! -e "$app/embedded.mobileprovision" && ! -d "$app/_CodeSignature" ]]
xcrun lipo "$app/Audnext" -verify_arch arm64
xcrun vtool -show-build "$app/Audnext"
ditto "$app" "$work/Payload/Audnext.app"
name="Audnext-$version-unsigned.ipa"
(cd "$work" && /usr/bin/zip -qry "$name" Payload)
/usr/bin/unzip -tq "$work/$name"
mv "$work/$name" "$out/$name"
(cd "$out" && shasum -a 256 "$name" | tee "$name.sha256")
