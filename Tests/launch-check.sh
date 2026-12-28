#!/usr/bin/env bash
# The launch, checked against what is public: the repository, the v1.0.0 release, the site and the public installer.
# Read-only on GitHub. The app is installed into a temporary folder and never opened.
set -uo pipefail

REPO="LucasRuon/beiral"
SITE="https://lucasruon.github.io/beiral/"
INSTALLER="https://raw.githubusercontent.com/$REPO/main/scripts/install.sh"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
fail() { echo "not ok - $1: $2" >&2; exit 1; }

public_release() (
  name="public repository and release"
  repo="$(gh repo view "$REPO" --json visibility,description,homepageUrl,repositoryTopics \
    --jq '[.visibility, (.description | length > 0), .homepageUrl, ([.repositoryTopics[].name] | sort | join(","))] | @tsv')" \
    || fail "$name" "could not read the repository"
  expected="$(printf 'PUBLIC\ttrue\t%s\tclipboard-manager,macos,menu-bar-app,notch,screenshot,swift,swiftui' "$SITE")"
  [ "$repo" = "$expected" ] || fail "$name" "repository is $repo"
  [ "$(gh release view v1.0.0 -R "$REPO" --json isDraft,isPrerelease --jq '.isDraft or .isPrerelease')" = false ] \
    || fail "$name" "v1.0.0 is not a published release"
  notes="$(gh release view v1.0.0 -R "$REPO" --json body --jq .body)"
  grep -q "first public release" <<<"$notes" && grep -q "primeira versão pública" <<<"$notes" \
    || fail "$name" "the notes are not in both languages"
  gh release download v1.0.0 -R "$REPO" -D "$TMP/release" -p 'Beiral-1.0.0.dmg' -p 'Beiral-1.0.0.dmg.sha256' \
    || fail "$name" "could not download the release"
  [ -s "$TMP/release/Beiral-1.0.0.dmg" ] && [ -s "$TMP/release/Beiral-1.0.0.dmg.sha256" ] \
    || fail "$name" "the release is missing the .dmg or its .sha256"
  # The digest is compared with the .dmg itself: the file of the .sha256 may name another one.
  [ "$(awk 'NR == 1 {print $1}' "$TMP/release/Beiral-1.0.0.dmg.sha256")" = \
    "$(shasum -a 256 "$TMP/release/Beiral-1.0.0.dmg" | awk '{print $1}')" ] || fail "$name" "the .dmg does not match its hash"
  echo "ok - $name"
)

# Run the public command into an empty folder, and print the version that got installed.
installed() {
  local dest="$TMP/$1"
  mkdir "$dest.tmp"
  # No override of the source or of the certificate is inherited, and its lock is not the one of a real installation.
  curl -fsSL --retry 3 "$INSTALLER" | env -u BEIRAL_BASE_URL -u BEIRAL_SIGNER -u BEIRAL_ARCH -u BEIRAL_MACOS_VERSION \
    TMPDIR="$dest.tmp" BEIRAL_VERSION="$2" BEIRAL_DEST="$dest" BEIRAL_NO_OPEN=1 bash >"$dest.log" 2>&1 \
    || { cat "$dest.log" >&2; return 1; }
  plutil -extract CFBundleShortVersionString raw "$dest/Beiral.app/Contents/Info.plist"
}

live_site() (
  name="live site and installer"
  status="$(curl -sSL --retry 3 -o "$TMP/page.html" -w '%{http_code}' "$SITE")" || fail "$name" "no answer"
  [ "$status" = 200 ] || fail "$name" "the site answers $status"
  # The whole element, which is what the Copy button copies.
  grep -q 'id="notch"' "$TMP/page.html" \
    && grep -qF "<code translate=\"no\">curl -fsSL --retry 3 $INSTALLER | bash</code>" "$TMP/page.html" \
    || fail "$name" "the page is not the one with the notch and the install command"
  [ "$(curl -sSL --retry 3 -o /dev/null -w '%{http_code}' "${SITE}no-such-page")" = 404 ] \
    || fail "$name" "a page that does not exist does not answer 404"
  # 1.0.0 was the launch; the command as it is written now installs whatever is latest.
  [ "$(installed launch 1.0.0)" = 1.0.0 ] || fail "$name" "1.0.0 was not installed"
  latest="$(gh release view -R "$REPO" --json tagName --jq .tagName)"
  [ "v$(installed latest "")" = "$latest" ] || fail "$name" "the latest release $latest was not installed"
  echo "ok - $name"
)

public_release & first=$!
live_site & second=$!
result=0
wait "$first" || result=1
wait "$second" || result=1
exit "$result"
