#!/usr/bin/env bash
# Verify every nested signature and every embedded certificate before publication.
set -Eeuo pipefail
fail() { echo "ERROR: $*" >&2; exit 1; }
trap 'status=$?; echo "ERROR: Command failed at line $LINENO: $BASH_COMMAND" >&2; exit "$status"' ERR
[ $# = 1 ] || fail "Usage: verify-signature.sh app"
APP="$1"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
codesign --verify --deep --strict "$APP" || fail "Bundle signature verification failed: $APP"
requirement="$(codesign -d -r- "$APP" 2>&1)" || fail "Could not read designated requirement: $APP: $requirement"
[[ "$requirement" == *'identifier "com.lucasruon.Beiral"'* ]] || fail "Missing Beiral bundle identifier in designated requirement: $APP"
[[ "$requirement" == *'certificate leaf = H"'* ]] || fail "Missing certificate leaf in designated requirement: $APP"
verify() {
  local item="$1" cert subject details status
  codesign --verify --strict "$item" || fail "Signature verification failed: $item"
  codesign -d --entitlements - --xml "$item" > "$WORK/entitlements" || fail "Could not read entitlements: $item"
  if grep -q get-task-allow "$WORK/entitlements"; then
    fail "get-task-allow in $item"
  else
    status=$?
    [ "$status" = 1 ] || fail "Could not inspect entitlements: $item"
  fi
  rm -f "$WORK"/cert*
  codesign -d "--extract-certificates=$WORK/cert" "$item" || fail "Could not extract certificates: $item"
  [ -f "$WORK/cert0" ] || fail "Missing Beiral certificate: $item"
  subject="$(openssl x509 -inform DER -in "$WORK/cert0" -noout -subject -nameopt RFC2253)" || fail "Could not read certificate subject: $item"
  [ "$subject" = "subject=CN=Beiral" ] || [ "$subject" = "subject= CN=Beiral" ] || fail "Expected CN=Beiral: $item"
  for cert in "$WORK"/cert*; do
    details="$(openssl x509 -inform DER -in "$cert" -text -noout)" || fail "Could not decode certificate $cert in $item"
    if grep -Eq 'email:|emailAddress|[[:alnum:]_.%+-]+@[[:alnum:].-]+' <<< "$details"; then
      fail "Certificate contains an email address: $item"
    else
      status=$?
      [ "$status" = 1 ] || fail "Could not inspect certificate text: $item"
    fi
  done
}
verify "$APP"
find "$APP/Contents" \( -name '*.appex' -o -name '*.dylib' -o -name '*.framework' -o -name '*.xpc' -o -name '*.app' \) -print0 > "$WORK/components"
while IFS= read -r -d '' item; do verify "$item"; done < "$WORK/components"
# Executables and libraries count whatever their name or folder.
find "$APP/Contents" -type f -print0 > "$WORK/files"
while IFS= read -r -d '' item; do
  if [[ "$(file -b "$item")" == Mach-O* ]]; then verify "$item"; fi
done < "$WORK/files"
