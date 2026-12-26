#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 1 || ( "$1" != --check && ! "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ) ]]; then
  echo "Usage: scripts/package.sh --check | vX.Y.Z" >&2
  exit 2
fi
identity=""
if [[ "$1" != --check ]]; then
  identity=${PINKIT_SIGNING_IDENTITY:-}
  if [[ ! "$identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo "A DMG requires a signing certificate fingerprint in PINKIT_SIGNING_IDENTITY." >&2
    exit 1
  fi
fi
mkdir -p build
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
if [[ "$1" != --check && "$1" != "v$version" ]]; then
  echo "Expected tag v$version, got $1" >&2
  exit 1
fi

if [[ -n "$identity" ]]; then
  keychain=${PINKIT_KEYCHAIN:-"$HOME/Library/Keychains/login.keychain-db"}
  codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
    --identifier io.github.wanggang8.PinKit.OCR --options runtime --entitlements OCR/OCR.entitlements \
    "$app/Contents/MacOS/PinKitOCR"
  codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
    --options runtime --entitlements PinKit/PinKit.entitlements "$app"
fi

verify_binary() {
  local binary=$1 identifier=$2 entitlements=$3 info dr arch
  if [[ -n "$identity" ]]; then
    local requirement="identifier \"$identifier\" and certificate leaf = H\"$identity\""
    codesign --verify --all-architectures --strict --verbose=2 -R="$requirement" "$binary"
    dr=$(codesign -d -r- "$binary" 2>&1 | sed -n 's/^designated => //p')
    if [[ -z "$dr" || "$dr" == *cdhash* ]]; then
      echo "Missing or build-specific designated requirement" >&2
      exit 1
    fi
  fi
  for arch in arm64 x86_64; do
    lipo "$binary" -verify_arch "$arch"
    info=$(codesign -dv --arch "$arch" "$binary" 2>&1)
    if [[ -z "$identity" ]]; then grep -Fx 'Signature=adhoc' <<<"$info"; fi
    grep -Fx "Identifier=$identifier" <<<"$info"
    codesign -d --arch "$arch" --entitlements - --xml "$binary" > "$work/entitlements.plist"
    plutil -convert xml1 -o "$work/expected.plist" "$entitlements"
    if [[ ! -s "$work/entitlements.plist" ]]; then
      plutil -create xml1 "$work/entitlements.plist"
    fi
    plutil -convert xml1 "$work/entitlements.plist"
    diff -u "$work/expected.plist" "$work/entitlements.plist"
  done
  if LC_ALL=C grep -aFq "$PWD/" "$binary"; then
    echo "Build directory found in release binary" >&2
    exit 1
  fi
}
verify_app() {
  codesign --verify --all-architectures --strict --deep --verbose=2 "$1"
  verify_binary "$1/Contents/MacOS/PinKit" io.github.wanggang8.PinKit PinKit/PinKit.entitlements
  verify_binary "$1/Contents/MacOS/PinKitOCR" io.github.wanggang8.PinKit.OCR OCR/OCR.entitlements
}
verify_app "$app"
if [[ "$1" == --check ]]; then
  echo "Verified PinKit $version ($number) for both architectures. No DMG requested."
  exit 0
fi

mkdir -p dist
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
