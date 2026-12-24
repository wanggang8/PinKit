#!/bin/bash
# Use a short-lived keychain on a hosted runner. The certificate itself must persist across releases.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${1:?Expected a version tag}"
: "${PINKIT_RELEASE_P12:?Missing release certificate}"
: "${PINKIT_RELEASE_PASSWORD:?Missing certificate password}"
: "${PINKIT_SIGNING_IDENTITY:?Missing release certificate fingerprint}"

# codesign also consults the user search list, even with --keychain.
original_keychains=()
while IFS= read -r path; do
  [[ -z "$path" ]] || original_keychains+=("$path")
done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"$//')
original_umask=$(umask)
umask 077
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/pinkit-sign.XXXXXX")
export PINKIT_KEYCHAIN="$work/signing.keychain-db"
cleanup() {
  if [[ -e "$PINKIT_KEYCHAIN" ]]; then
    security delete-keychain "$PINKIT_KEYCHAIN"
    if (( ${#original_keychains[@]} )); then
      security list-keychains -d user -s "${original_keychains[@]}"
    fi
  fi
  rm -rf "$work"
}
trap cleanup EXIT

password=$(openssl rand -hex 32)
printf '%s' "$PINKIT_RELEASE_P12" | base64 -D >"$work/signing.p12"
unset PINKIT_RELEASE_P12
security create-keychain -p "$password" "$PINKIT_KEYCHAIN"
security set-keychain-settings -lut 1800 "$PINKIT_KEYCHAIN"
security unlock-keychain -p "$password" "$PINKIT_KEYCHAIN"
if (( ${#original_keychains[@]} )); then
  security list-keychains -d user -s "$PINKIT_KEYCHAIN" "${original_keychains[@]}"
else
  security list-keychains -d user -s "$PINKIT_KEYCHAIN"
fi
security import "$work/signing.p12" -k "$PINKIT_KEYCHAIN" -P "$PINKIT_RELEASE_PASSWORD" -T /usr/bin/codesign
unset PINKIT_RELEASE_PASSWORD
rm "$work/signing.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$PINKIT_KEYCHAIN" >/dev/null
unset password
if ! security find-identity -p codesigning | grep -Fi "$PINKIT_SIGNING_IDENTITY" >/dev/null; then
  echo "Release identity missing from the runner's code signing search list." >&2
  exit 1
fi
umask "$original_umask"
scripts/package.sh "$1"
