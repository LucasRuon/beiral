#!/usr/bin/env bash
# Build and sign the Beiral app bundle.
#   ./scripts/build.sh            → build/Beiral.app
#   ./scripts/build.sh --install  → also copies it to /Applications and opens it
# Identity: BEIRAL_SIGN_IDENTITY ("-" = ad-hoc) > Beiral certificate > ad-hoc.
# A stable identity keeps the macOS permissions (Automation etc.) across builds.
set -euo pipefail
cd "$(dirname "$0")/.."

# The constant values let appintentsmetadataprocessor describe the Shortcuts actions (Xcode does this by itself).
SWIFT_FLAGS=(-Xswiftc -emit-const-values -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file
             -Xswiftc -Xfrontend -Xswiftc "$PWD/scripts/appintents-protocols.json")
swift build -c release --arch arm64 "${SWIFT_FLAGS[@]}"
BIN="$(swift build -c release --arch arm64 "${SWIFT_FLAGS[@]}" --show-bin-path)/Beiral"

APP="build/Beiral.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Beiral"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Translations: macOS picks en.lproj or pt.lproj from AppleLanguages or the system list.
cp -R Resources/*.lproj "$APP/Contents/Resources/"
# The licenses ask for their notices in every copy.
cp LICENSE THIRD-PARTY-LICENSES.md "$APP/Contents/Resources/"

# MediaRemote bridge: dylib + perl script (Apple's perl is what loads the dylib).
BRIDGE="$APP/Contents/Resources/mediabridge"
mkdir -p "$BRIDGE"
clang -dynamiclib -fobjc-arc -fmodules -arch arm64 -mmacosx-version-min=26.0 \
  -o "$BRIDGE/libmediabridge.dylib" Helper/mediabridge.m
cp Helper/mediabridge.pl "$BRIDGE/mediabridge.pl"

# Shortcuts app actions: Contents/Resources/Metadata.appintents.
make_intents_metadata() {
  local work consts xcode
  if ! xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    echo "WARNING: appintentsmetadataprocessor not found (install Xcode): no actions in the Shortcuts app." >&2
    return 1
  fi
  consts="$(find "$PWD/.build" -path '*/Beiral.build/Release/*' -name '*.swiftconstvalues' 2>/dev/null || true)"
  [ -n "$consts" ] || { echo "WARNING: the compiler produced no constant values: no actions in the Shortcuts app." >&2; return 1; }
  work="$(mktemp -d)"
  find "$PWD/Sources/Beiral" -name '*.swift' > "$work/sources.txt"
  printf '%s\n' "$consts" > "$work/consts.txt"
  xcode="$(xcodebuild -version 2>/dev/null | awk '/Build version/ {print $3}')"
  xcrun appintentsmetadataprocessor --quiet-warnings --force \
    --output "$APP/Contents/Resources" --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swift)")")")" \
    --module-name Beiral --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "${xcode:-0}" \
    --platform-family macOS --deployment-target 26.0 --target-triple arm64-apple-macos26.0 \
    --source-file-list "$work/sources.txt" --swift-const-vals-list "$work/consts.txt" >/dev/null 2>"$work/log" \
    || { cat "$work/log" >&2; rm -rf "$work"; return 1; }
  rm -rf "$work"
  grep -q RecentClipsIntent "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata"
}
make_intents_metadata || echo "WARNING: the Shortcuts app will not list Beiral actions." >&2

# Share extension: Contents/PlugIns/BeiralShare.appex, sandboxed, signed before the app.
APPEX="$APP/Contents/PlugIns/BeiralShare.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp "$(dirname "$BIN")/BeiralShare" "$APPEX/Contents/MacOS/BeiralShare"
cp Resources/Share/Info.plist "$APPEX/Contents/Info.plist"
mkdir -p "$APPEX/Contents/Resources"
cp -R Resources/Share/*.lproj "$APPEX/Contents/Resources/"
for key in CFBundleShortVersionString CFBundleVersion; do
  /usr/libexec/PlistBuddy -c "Set $key $(/usr/libexec/PlistBuddy -c "Print $key" Resources/Info.plist)" "$APPEX/Contents/Info.plist"
done

KEYCHAIN_ARGS=()
if [ -n "${BEIRAL_SIGN_KEYCHAIN:-}" ]; then KEYCHAIN_ARGS=(--keychain "$BEIRAL_SIGN_KEYCHAIN"); fi
ID="${BEIRAL_SIGN_IDENTITY:-$(security find-identity -p codesigning ${BEIRAL_SIGN_KEYCHAIN:+"$BEIRAL_SIGN_KEYCHAIN"} 2>/dev/null | awk -F'"' '$2 == "Beiral" {split($1,a," "); print a[2]; exit}')}"
ID="${ID:--}"
if [ "${BEIRAL_RELEASE:-0}" = 1 ] && [ "$ID" = - ]; then
  echo "ERROR: Release builds require the Beiral certificate." >&2
  exit 1
fi
codesign --force --sign "$ID" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$BRIDGE/libmediabridge.dylib"
codesign --force --options runtime --entitlements Resources/Share/BeiralShare.entitlements --sign "$ID" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$APPEX"
codesign --force --options runtime --entitlements Resources/Beiral.entitlements --sign "$ID" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$APP"
if [ "$ID" != - ] || [ "${BEIRAL_RELEASE:-0}" = 1 ]; then bash scripts/verify-signature.sh "$APP"; fi
codesign --verify --strict --deep "$APP"
echo "OK: $APP (signed with: $ID)"

if [ "${1:-}" = "--install" ]; then
  pkill -x Beiral 2>/dev/null || true
  # While recording, the app saves before quitting: wait (up to 60 s) so the bundle is not swapped under it.
  for _ in $(seq 300); do pgrep -x "Beiral" >/dev/null || break; sleep 0.2; done
  rm -rf /Applications/Beiral.app
  cp -R "$APP" /Applications/Beiral.app
  open /Applications/Beiral.app
  echo "Installed in /Applications/Beiral.app"
fi
