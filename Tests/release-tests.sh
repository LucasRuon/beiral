#!/usr/bin/env bash
# These integration proofs require real macOS disk images and signed bundles.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
export BEIRAL_TEST_DMG="${BEIRAL_TEST_DMG:-$PWD/build/Beiral-$version.dmg}"
export BEIRAL_TEST_APP="${BEIRAL_TEST_APP:-$PWD/build/Beiral.app}"
fixture="$(mktemp -d)"
rmdir "$fixture"
trap 'bash Tests/release-fixture.sh cleanup "$fixture" >&2' EXIT
bash Tests/release-fixture.sh "$fixture" >&2
export BEIRAL_TEST_KEYCHAIN="$fixture/test.keychain-db"
python3 Tests/release-tests.py
