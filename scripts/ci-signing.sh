#!/usr/bin/env bash
# Load the Beiral signing certificate from GitHub secrets.
#   scripts/ci-signing.sh import release   require the certificate for publication
#   scripts/ci-signing.sh import pr           allow an ad hoc test DMG if no secret is set
#   scripts/ci-signing.sh cleanup             delete the temporary keychain at job end
#
# Import BEIRAL_SIGN_P12 (base64) using BEIRAL_SIGN_P12_PASSWORD into a temporary
# keychain in RUNNER_TEMP or TMPDIR. Export BEIRAL_SIGN_IDENTITY (the Beiral SHA-1)
# and BEIRAL_SIGN_KEYCHAIN for scripts/build.sh via GITHUB_ENV and stdout.
# Invalid credentials fail in both modes. Keep the user keychain search list intact
# by passing --keychain to codesign.
set -euo pipefail

BASE="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
STATE="${BASE%/}/beiral-signing"
KEYCHAIN="$STATE/beiral-signing.keychain-db"
LIST_BEFORE="$STATE/keychains-before.txt"

emit() {
    if [ -n "${GITHUB_ENV:-}" ]; then echo "$1" >> "$GITHUB_ENV"; fi
    echo "$1"
}

user_keychains() { security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }

restore_keychains() {
    [ -f "$LIST_BEFORE" ] || return 0
    [ "$(user_keychains)" = "$(cat "$LIST_BEFORE")" ] && return 0
    local list=() k
    while IFS= read -r k; do [ -n "$k" ] && list+=("$k"); done < "$LIST_BEFORE"
    security list-keychains -d user -s ${list[@]+"${list[@]}"}
}

cleanup() {
    if [ -e "$KEYCHAIN" ]; then
        security delete-keychain "$KEYCHAIN" 2>/dev/null || rm -f "$KEYCHAIN"
    fi
    restore_keychains
    rm -rf "$STATE"
    echo "Deleted temporary signing keychain."
}

fail_missing() {
    echo "::error::Missing signing certificate. $1 Releases require the Beiral certificate. Run scripts/make-signing-cert.sh and set BEIRAL_SIGN_P12 and BEIRAL_SIGN_P12_PASSWORD."
    exit 1
}

import() {
    local mode="${1:-}"
    case "$mode" in
        release | pr) ;;
        *) echo "usage: scripts/ci-signing.sh import release|pr" >&2; exit 2 ;;
    esac

    if [ -z "${BEIRAL_SIGN_P12:-}" ]; then
        if [ "$mode" = release ]; then fail_missing "BEIRAL_SIGN_P12 is unset."; fi
        echo "::warning::BEIRAL_SIGN_P12 is unset. Using ad hoc signing for this test DMG. macOS permissions will not persist."
        emit "BEIRAL_SIGN_IDENTITY=-"
        return 0
    fi

    [ ! -e "$STATE" ] || cleanup >/dev/null
    mkdir -p "$STATE"
    chmod 700 "$STATE"
    user_keychains > "$LIST_BEFORE"

    local p12="$STATE/beiral.p12" pass
    pass="$(openssl rand -hex 24)"
    if ! printf '%s' "$BEIRAL_SIGN_P12" | tr -d ' \r\n' | base64 --decode > "$p12" 2>/dev/null || [ ! -s "$p12" ]; then
        cleanup >/dev/null
        fail_missing "BEIRAL_SIGN_P12 is not valid base64."
    fi

    trap cleanup ERR
    security create-keychain -p "$pass" "$KEYCHAIN"
    restore_keychains # create-keychain may add the new keychain to the user search list.
    security set-keychain-settings "$KEYCHAIN" # Disable automatic locking during the build.
    security unlock-keychain -p "$pass" "$KEYCHAIN"

    if ! security import "$p12" -k "$KEYCHAIN" -f pkcs12 -P "${BEIRAL_SIGN_P12_PASSWORD:-}" -T /usr/bin/codesign >/dev/null 2>&1; then
        cleanup >/dev/null
        fail_missing "Import failed. Check BEIRAL_SIGN_P12 and BEIRAL_SIGN_P12_PASSWORD."
    fi
    rm -f "$p12"
    # Let codesign access the key without prompting.
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$KEYCHAIN" >/dev/null 2>&1

    local sha1
    sha1="$(security find-identity -p codesigning "$KEYCHAIN" |
        awk -F'"' '$2 == "Beiral" {split($1, f, " "); print f[2]; exit}')"
    if [ -z "$sha1" ]; then
        cleanup >/dev/null
        fail_missing "BEIRAL_SIGN_P12 contains no \"Beiral\" signing identity."
    fi

    echo "Imported the Beiral certificate (SHA-1 $sha1) into $KEYCHAIN."
    emit "BEIRAL_SIGN_IDENTITY=$sha1"
    emit "BEIRAL_SIGN_KEYCHAIN=$KEYCHAIN"
}

case "${1:-}" in
    import) import "${2:-}" ;;
    cleanup) cleanup ;;
    *) echo "usage: scripts/ci-signing.sh import release|pr | cleanup" >&2; exit 2 ;;
esac
