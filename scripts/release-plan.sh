#!/usr/bin/env bash
# Decide whether a commit needs a new GitHub release.
#   scripts/release-plan.sh <ref>         publish on main if the version has no tag
#   scripts/release-plan.sh <ref> <base>  reject changes to a released version
# Write version, tag and publish to stdout and GITHUB_OUTPUT when available.
set -euo pipefail
cd "$(dirname "$0")/.."

# Files that affect the DMG or the installer published with it.
APP_PATHS=(LICENSE THIRD-PARTY-LICENSES.md Sources Resources Helper Package.swift Package.resolved scripts/build.sh scripts/appintents-protocols.json scripts/make-dmg.sh
           scripts/make-icon.swift scripts/dmg scripts/install.sh scripts/verify-signature.sh scripts/ci-signing.sh scripts/make-signing-cert.sh)

fail() { echo "::error::$*" >&2; exit 1; }
emit() {
    echo "$1"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; fi
}
has_tag() { git rev-parse --verify --quiet "refs/tags/$1" >/dev/null; }
build_of() { git show "$1:Resources/Info.plist" | plutil -extract CFBundleVersion raw -o - -; }
latest_tag() { git tag --list 'v[0-9]*' | sort -V | tail -n 1; }
# A new version comes after the latest release, in the version and in the build number.
require_increase() {
    local latest; latest=$(latest_tag)
    [ -n "$latest" ] || return 0
    [ "$(printf '%s\n' "$latest" "$tag" | sort -V | tail -n 1)" = "$tag" ] \
        || fail "Version $version is older than the latest release ($latest)."
    [ "$(build_of "$head")" -gt "$(build_of "$latest")" ] \
        || fail "CFBundleVersion must be higher than in $latest."
}
touches_app() { ! git diff --quiet "$1" "$2" -- "${APP_PATHS[@]}"; }

[ $# -ge 1 ] && [ $# -le 2 ] || fail "usage: scripts/release-plan.sh <ref> [<base>]"
head=$1
base=${2:-}

version=$(git show "$head:Resources/Info.plist" | plutil -extract CFBundleShortVersionString raw -o - - 2>/dev/null) \
    || fail "CFBundleShortVersionString missing from Resources/Info.plist."
[[ "$version" =~ ^(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}$ ]] || fail "Invalid version in Info.plist: $version"
tag="v$version"
emit "version=$version"
emit "tag=$tag"

if [ -n "$base" ]; then
    merge_base=$(git merge-base "$base" "$head")
    if touches_app "$merge_base" "$head"; then
        if has_tag "$tag"; then
            message="This PR changes the DMG, but version $version already has a release ($tag)."
            fail "$message Bump CFBundleShortVersionString and CFBundleVersion in Resources/Info.plist."
        fi
        require_increase
    fi
    emit "publish=false"
elif has_tag "$tag"; then
    # The PR enforces version bumps. Only warn here, e.g. after a no-release merge.
    if touches_app "$tag" "$head"; then
        echo "::warning::App files changed after $tag without a version bump. Skipping publication."
    fi
    emit "publish=false"
else
    require_increase
    emit "publish=true"
fi
