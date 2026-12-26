#!/usr/bin/env bash
# Build and sign the Beiral app bundle.
#   ./scripts/build.sh            → build/Beiral.app
#   ./scripts/build.sh --install  → também copia para /Applications e abre
# Identidade: BEIRAL_SIGN_IDENTITY ("-" = ad-hoc) > Apple Development > ad-hoc.
# Uma identidade estável mantém as permissões do macOS (Automação etc.) entre builds.
set -euo pipefail
cd "$(dirname "$0")/.."

# Os valores constantes deixam o appintentsmetadataprocessor descrever as ações do app Atalhos (o Xcode faz isto
# sozinho). Portado do Ledge.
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

# Ponte do MediaRemote: dylib + script perl (o perl da Apple é quem carrega a dylib).
BRIDGE="$APP/Contents/Resources/mediabridge"
mkdir -p "$BRIDGE"
clang -dynamiclib -fobjc-arc -fmodules -arch arm64 -mmacosx-version-min=26.0 \
  -o "$BRIDGE/libmediabridge.dylib" Helper/mediabridge.m
cp Helper/mediabridge.pl "$BRIDGE/mediabridge.pl"

# Ações do app Atalhos: Contents/Resources/Metadata.appintents.
make_intents_metadata() {
  local work consts xcode
  if ! xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    echo "AVISO: appintentsmetadataprocessor não encontrado (instale o Xcode): sem ações no app Atalhos." >&2
    return 1
  fi
  consts="$(find "$PWD/.build" -path '*/Beiral.build/Release/*' -name '*.swiftconstvalues' 2>/dev/null || true)"
  [ -n "$consts" ] || { echo "AVISO: o compilador não gerou os valores constantes: sem ações no app Atalhos." >&2; return 1; }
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
make_intents_metadata || echo "AVISO: o app Atalhos não vai listar as ações do Beiral." >&2

# Extensão Compartilhar: Contents/PlugIns/BeiralShare.appex, em sandbox, assinada antes do app. Portado do Ledge.
APPEX="$APP/Contents/PlugIns/BeiralShare.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp "$(dirname "$BIN")/BeiralShare" "$APPEX/Contents/MacOS/BeiralShare"
cp Resources/Share/Info.plist "$APPEX/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
  /usr/libexec/PlistBuddy -c "Set $key $(/usr/libexec/PlistBuddy -c "Print $key" Resources/Info.plist)" "$APPEX/Contents/Info.plist"
done

ID="${BEIRAL_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')}"
ID="${ID:--}"
codesign --force --sign "$ID" "$BRIDGE/libmediabridge.dylib"
codesign --force --options runtime --entitlements Resources/Share/BeiralShare.entitlements --sign "$ID" "$APPEX"
codesign --force --options runtime --entitlements Resources/Beiral.entitlements --sign "$ID" "$APP"
codesign --verify --strict --deep "$APP"
echo "OK: $APP (assinado com: $ID)"

if [ "${1:-}" = "--install" ]; then
  pkill -x Beiral 2>/dev/null || true
  # Gravando, o app salva antes de sair: espera (até 60 s) para não trocar o pacote debaixo dele.
  for _ in $(seq 300); do pgrep -x "Beiral" >/dev/null || break; sleep 0.2; done
  rm -rf /Applications/Beiral.app
  cp -R "$APP" /Applications/Beiral.app
  open /Applications/Beiral.app
  echo "Instalado em /Applications/Beiral.app"
fi
