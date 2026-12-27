#!/usr/bin/env bash
# Create a disposable identity without importing into the login keychain.
set -euo pipefail
if [ "${1:-}" = cleanup ]; then
  dir="${2:?}"
  if [ -e "$dir/test.keychain-db" ]; then security delete-keychain "$dir/test.keychain-db"; fi
  if [ -f "$dir/search-list" ]; then
    list=()
    while IFS= read -r item; do list+=("$item"); done < "$dir/search-list"
    security list-keychains -d user -s "${list[@]}"
  fi
  rm -rf "$dir"
  exit
fi
dir="${1:?Usage: release-fixture.sh external-directory}"
[ ! -e "$dir" ] || { echo "Fixture directory already exists" >&2; exit 1; }
mkdir -p "$dir"
security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//' > "$dir/search-list"
trap 'bash "$0" cleanup "$dir"' ERR
trap 'bash "$0" cleanup "$dir"; exit 1' HUP INT TERM
security create-keychain -p disposable "$dir/test.keychain-db"
security set-keychain-settings "$dir/test.keychain-db" # Disable automatic locking: the build can take longer.
list=()
while IFS= read -r item; do list+=("$item"); done < "$dir/search-list"
security list-keychains -d user -s "${list[@]}"
security unlock-keychain -p disposable "$dir/test.keychain-db"
BEIRAL_KEYCHAIN="$dir/test.keychain-db" bash scripts/make-signing-cert.sh "$dir/export" > "$dir/certificate.log"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k disposable "$dir/test.keychain-db" >/dev/null
if [ -n "${GITHUB_ENV:-}" ]; then
  echo "BEIRAL_SIGN_IDENTITY=Beiral" >> "$GITHUB_ENV"
  echo "BEIRAL_SIGN_KEYCHAIN=$dir/test.keychain-db" >> "$GITHUB_ENV"
fi
