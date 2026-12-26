#!/usr/bin/env bash
# Install or update Beiral from the latest GitHub release.
#   curl -fsSL --retry 3 https://raw.githubusercontent.com/LucasRuon/beiral/main/scripts/install.sh | bash
#
# Download the DMG with curl, verify its SHA-256, copy the app and clear its
# quarantine flag before launching. Beiral is not notarized by Apple.
# Overrides: BEIRAL_VERSION, BEIRAL_DEST, BEIRAL_BASE_URL (repository root),
# BEIRAL_SIGNER, BEIRAL_MACOS_VERSION, BEIRAL_ARCH, BEIRAL_NO_OPEN=1. SHA-256 is always verified.
set -euo pipefail

REPO="LucasRuon/beiral"
# SHA-1 of the certificate that signs the releases. Only an app signed with it is installed.
SIGNER="${BEIRAL_SIGNER-c1f134a223cca6ae9d857e9848a5dbb67e1c93a6}"
DEST="${BEIRAL_DEST:-/Applications}"
if [ -z "${BEIRAL_DEST:-}" ] && [ ! -e "$DEST/Beiral.app" ] && [ -d "$HOME/Applications/Beiral.app" ]; then
  DEST="$HOME/Applications"
fi
APP="$DEST/Beiral.app"

fail() { echo "Error: $*" >&2; exit 1; }
info() { echo "▸ $*"; }
is_beiral() { [ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" = "com.lucasruon.Beiral" ]; }
signed_by_us() { codesign --verify --deep --strict -R="identifier \"com.lucasruon.Beiral\" and certificate leaf = H\"$SIGNER\"" "$1" 2>/dev/null; }
version() { plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist" 2>/dev/null; }

[[ "$SIGNER" =~ ^[0-9a-fA-F]{40}$ ]] || fail "This installer does not know the certificate of the releases."
[ "$(uname -s)" = "Darwin" ] || fail "Beiral runs only on macOS."
[ "${BEIRAL_ARCH:-$(uname -m)}" = "arm64" ] || fail "Beiral requires Apple Silicon (arm64)."
OS_VERSION="${BEIRAL_MACOS_VERSION:-$(sw_vers -productVersion)}"
MAJOR="${OS_VERSION%%.*}"
[ "$MAJOR" -ge 26 ] || fail "Beiral requires macOS 26 (Tahoe) or later. This Mac runs $OS_VERSION."

# One installation at a time: the link holds the process that is installing.
LOCK="${TMPDIR:-/tmp}/com.lucasruon.Beiral.install"
if ! ln -s "$$" "$LOCK" 2>/dev/null; then
  OWNER="$(readlink "$LOCK" || true)"
  if kill -0 "$OWNER" 2>/dev/null; then fail "Another installation of Beiral is running."; fi
  # Its process is gone. Of all that see this, only the one that makes the second link removes the first.
  ln -s "$$" "$LOCK.$OWNER" 2>/dev/null || fail "Another installation of Beiral is running."
  if [ "$(readlink "$LOCK" || true)" = "$OWNER" ]; then rm -f "$LOCK"; fi
  TAKEN=0
  ln -s "$$" "$LOCK" 2>/dev/null || TAKEN=1
  rm -f "$LOCK.$OWNER"
  [ "$TAKEN" = 0 ] || fail "Another installation of Beiral is running."
fi
trap 'rm -f "$LOCK"' EXIT
trap 'exit 1' HUP INT TERM

# Follow /releases/latest to /tag/vX.Y.Z to avoid GitHub API rate limits.
if [ -n "${BEIRAL_VERSION:-}" ]; then
  VERSION="${BEIRAL_VERSION#v}"
else
  FINAL_URL="$(curl -fsSL --retry 3 -o /dev/null -w '%{url_effective}' "${BEIRAL_BASE_URL:-https://github.com/$REPO}/releases/latest")" \
    || fail "Could not check the latest version."
  VERSION="${FINAL_URL##*/v}"
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Could not determine a valid version."

if [ -e "$APP" ] || [ -L "$APP" ]; then
  is_beiral "$APP" || fail "Another item already exists at $APP. It was left untouched."
  CURRENT="$(version "$APP" || true)"
  # Never replace a newer version. The same version is replaced when it is not the one from the release.
  if [[ "$CURRENT" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
     [ "$(printf '%s\n' "$CURRENT" "$VERSION" | sort -V | tail -n 1)" = "$CURRENT" ] &&
     [ -x "$APP/Contents/MacOS/Beiral" ] && codesign --verify --strict "$APP" 2>/dev/null &&
     { [ "$CURRENT" != "$VERSION" ] || signed_by_us "$APP"; }; then
    info "Beiral $CURRENT is up to date at $APP (latest release: $VERSION)."
    exit 0
  fi
  info "Updating Beiral${CURRENT:+ $CURRENT} to $VERSION in ${DEST}…"
else
  CURRENT="none"
  info "Installing Beiral $VERSION in ${DEST}…"
fi

DMG="Beiral-$VERSION.dmg"
BASE="${BEIRAL_BASE_URL:-https://github.com/$REPO}/releases/download/v$VERSION"
TMP="$(mktemp -d)"
MP="$TMP/mount"
STAGE=""
COMMITTED=0
READY=0
SUDO=""
mkdir -p "$MP"

cleanup() {
  if [ -n "$STAGE" ]; then
    if [ "$COMMITTED" = 0 ]; then
      # What is at the destination is ours only once the new app has left the staging directory.
      if [ "$READY" = 1 ] && ! $SUDO test -e "$STAGE/Beiral.app"; then $SUDO rm -rf "$APP"; fi
      if $SUDO test -e "$STAGE/previous.app"; then
        if [ -e "$APP" ] || [ -L "$APP" ]; then
          echo "Another item took the place of Beiral. The previous app is at $STAGE/previous.app" >&2
          hdiutil detach "$MP" -quiet -force 2>/dev/null || true
          rm -rf "$TMP"
          return
        fi
        $SUDO mv "$STAGE/previous.app" "$APP" || { echo "Recover the previous app from $STAGE/previous.app" >&2; return; }
      fi
    fi
    $SUDO rm -rf "$STAGE"
  fi
  hdiutil detach "$MP" -quiet -force 2>/dev/null || true
  rm -rf "$TMP"
}
trap 'cleanup; rm -f "$LOCK"' EXIT

info "Downloading Beiral ${VERSION}…"
curl -fL --retry 3 --progress-bar -o "$TMP/$DMG" "$BASE/$DMG" || fail "Could not download $BASE/$DMG"

info "Verifying the SHA-256 checksum…"
curl -fsSL --retry 3 -o "$TMP/$DMG.sha256" "$BASE/$DMG.sha256" || fail "Could not download the SHA-256 checksum for version $VERSION."
EXPECTED="$(awk 'NR == 1 {print $1}' "$TMP/$DMG.sha256")"
ACTUAL="$(shasum -a 256 "$TMP/$DMG" | awk '{print $1}')"
[[ "$EXPECTED" =~ ^[0-9a-fA-F]{64}$ ]] && [ "$EXPECTED" = "$ACTUAL" ] || fail "SHA-256 mismatch (expected $EXPECTED, got $ACTUAL)."

info "Mounting the disk image…"
hdiutil attach "$TMP/$DMG" -nobrowse -readonly -quiet -mountpoint "$MP" || fail "Could not mount the DMG."
is_beiral "$MP/Beiral.app" || fail "The DMG does not contain Beiral.app."
[ "$(version "$MP/Beiral.app")" = "$VERSION" ] \
  || fail "The app in the DMG does not match version $VERSION."

# Replace the existing app only after copying and verifying the new one on the same volume.
mkdir -p "$DEST"
[ -w "$DEST" ] || SUDO="sudo"
STAGE="$($SUDO mktemp -d "$DEST/.beiral.XXXXXX")"
# Copying FinderInfo from the HFS+ disk would break strict signature verification.
$SUDO /bin/cp -RX "$MP/Beiral.app" "$STAGE/Beiral.app"
$SUDO codesign --verify --deep --strict "$STAGE/Beiral.app" || fail "Invalid app signature."
signed_by_us "$MP/Beiral.app" || fail "The app is not signed with the certificate of the Beiral releases."
# cp -X normally drops quarantine; remove it if the filesystem retained it.
if $SUDO xattr -r "$STAGE/Beiral.app" | grep -q com.apple.quarantine; then
  $SUDO xattr -dr com.apple.quarantine "$STAGE/Beiral.app"
fi

if [ "${BEIRAL_NO_OPEN:-0}" != 1 ] && [ -d "$APP" ] && pgrep -x Beiral >/dev/null 2>&1; then
  info "Quitting Beiral…"
  osascript -e 'tell application "Beiral" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Beiral >/dev/null 2>&1 || break; sleep 0.5; done
  if pgrep -x Beiral >/dev/null 2>&1; then
    fail "Quit Beiral and run the command again."
  fi
fi

# Read from the mounted image. Only root can access the staging directory under sudo.
# Ad hoc signatures use an implicit requirement prefixed with a hash.
requirement() { codesign -d -r- "$1" 2>&1 | sed -n 's/^#* *designated => //p' || true; }
# Another installation may have finished during the download.
if [ -e "$APP" ] || [ -L "$APP" ]; then
  is_beiral "$APP" || fail "Another item already exists at $APP. It was left untouched."
  NOW="$(version "$APP" || true)"
else
  NOW="none"
fi
[ "$NOW" = "$CURRENT" ] || fail "Beiral changed at $APP during the download. Run the command again."
HAD_APP=0
OLD_REQUIREMENT=""
if [ -d "$APP" ]; then
  HAD_APP=1
  OLD_REQUIREMENT="$(requirement "$APP")"
fi
NEW_REQUIREMENT="$(requirement "$MP/Beiral.app")"

if [ -d "$APP" ]; then
  $SUDO mv "$APP" "$STAGE/previous.app"
fi
READY=1
$SUDO mv "$STAGE/Beiral.app" "$APP"

if [ "$HAD_APP" = 1 ] && { [ -z "$OLD_REQUIREMENT" ] || [ "$OLD_REQUIREMENT" != "$NEW_REQUIREMENT" ]; }; then
  # The old app would come back without its permissions: from here on the new one stays, even if it does not open.
  COMMITTED=1
  info "Beiral’s signature changed. macOS will ask for permissions again one last time."
  if ! tccutil reset All com.lucasruon.Beiral; then
    info "Remove old Beiral permissions in System Settings › Privacy & Security."
  fi
fi

if [ "${BEIRAL_NO_OPEN:-0}" != 1 ]; then open "$APP" || fail "Could not open $APP."; fi
COMMITTED=1
info "Installed Beiral $VERSION at $APP"
