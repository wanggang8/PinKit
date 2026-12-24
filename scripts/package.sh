#!/bin/bash
# Build a universal preview without a signing identity or keychain access.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build dist
work=$(mktemp -d "$PWD/build/package.XXXXXX")
device=""
cleanup() {
  if [[ -n "$device" ]]; then diskutil eject "$device" || return 1; fi
  rm -rf "$work"
}
trap cleanup EXIT

xcodebuild -project PinKit.xcodeproj -scheme PinKit -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$work/Derived" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO ONLY_ACTIVE_ARCH=NO \
  DEPLOYMENT_POSTPROCESSING=YES DEPLOYMENT_LOCATION=NO STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=all build
app="$work/Derived/Build/Products/Release/PinKit.app"
plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
number=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$number" =~ ^[0-9]+$ ]]
if [[ -n "${1:-}" && "$1" != "v$version" ]]; then
  echo "Expected tag v$version, got $1" >&2
  exit 1
fi

verify_app() {
  codesign --verify --all-architectures --strict --deep --verbose=2 "$1"
  for arch in arm64 x86_64; do
    lipo "$1/Contents/MacOS/PinKit" -verify_arch "$arch"
    info=$(codesign -dv --arch "$arch" "$1" 2>&1)
    grep -Fx 'Signature=adhoc' <<<"$info"
    grep -Fx 'Identifier=io.github.wanggang8.PinKit' <<<"$info"
  done
  if LC_ALL=C grep -aFq "$PWD/" "$1/Contents/MacOS/PinKit"; then
    echo "Build directory found in release binary" >&2
    exit 1
  fi
  codesign -d --entitlements - --xml "$1" > "$work/entitlements.plist"
  plutil -convert xml1 -o "$work/expected.plist" PinKit/PinKit.entitlements
  plutil -convert xml1 "$work/entitlements.plist"
  diff -u "$work/expected.plist" "$work/entitlements.plist"
}
verify_app "$app"

name="PinKit-$version-$number-universal.dmg"
dmg="$work/$name"
mkdir "$work/payload"
ditto "$app" "$work/payload/拾屏.app"
ln -s /Applications "$work/payload/Applications"
if diskutil image create from --help >/dev/null 2>&1; then
  diskutil image create from --format UDZO --volumeName "拾屏 $version" "$work/payload" "$dmg"
else
  hdiutil create -format UDZO -volname "拾屏 $version" -srcfolder "$work/payload" "$dmg"
fi
hdiutil verify "$dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$work/mounted" "$dmg" > "$work/attached"
device=$(awk '/^\/dev\/disk/{print $1;exit}' "$work/attached")
[[ -n "$device" && "$(readlink "$work/mounted/Applications")" == /Applications ]]
ditto "$work/mounted/拾屏.app" "$work/copy/拾屏.app"
verify_app "$work/copy/拾屏.app"
diff -qr "$app" "$work/copy/拾屏.app"
diskutil eject "$device"
device=""
(cd "$work" && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
mv "$dmg" "$dmg.sha256" dist/
