#!/bin/bash
# Local test builds can be ad hoc. A release must use the configured identity.
set -euo pipefail
cd "$(dirname "$0")/.."
identity=${PINKIT_SIGNING_IDENTITY:-}
if [[ -n "$identity" && ! "$identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
  echo "Expected a code signing certificate SHA-1 fingerprint." >&2
  exit 1
fi
if [[ -n "${1:-}" && -z "$identity" ]]; then
  echo "Refusing an ad hoc release. Set PINKIT_SIGNING_IDENTITY to the existing signing certificate." >&2
  exit 1
fi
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

if [[ -n "$identity" ]]; then
  keychain=${PINKIT_KEYCHAIN:-"$HOME/Library/Keychains/login.keychain-db"}
  codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
    --options runtime --entitlements PinKit/PinKit.entitlements "$app"
fi

verify_app() {
  if [[ -n "$identity" ]]; then
    local requirement="identifier \"io.github.wanggang8.PinKit\" and certificate leaf = H\"$identity\""
    codesign --verify --all-architectures --strict --deep --verbose=2 -R="$requirement" "$1"
    local dr
    dr=$(codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p')
    if [[ -z "$dr" || "$dr" == *cdhash* ]]; then
      echo "Missing or build-specific designated requirement" >&2
      exit 1
    fi
  else
    codesign --verify --all-architectures --strict --deep --verbose=2 "$1"
  fi
  for arch in arm64 x86_64; do
    lipo "$1/Contents/MacOS/PinKit" -verify_arch "$arch"
    info=$(codesign -dv --arch "$arch" "$1" 2>&1)
    if [[ -z "$identity" ]]; then grep -Fx 'Signature=adhoc' <<<"$info"; fi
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
if [[ -z "$identity" ]]; then name="PinKit-$version-$number-adhoc.dmg"; fi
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
