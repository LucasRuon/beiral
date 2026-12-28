#!/usr/bin/env bash
# Proofs of the translations: each block prints one "ok - ..." line. Builds the app (ad-hoc signature) and runs its
# binary only in --resolve-strings mode, which prints what each key resolves to and leaves.
set -euo pipefail
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "not ok - $*" >&2; exit 1; }

# C17: the check passes on the delivered tree and rejects each of the four defects with file and line, including
# Portuguese without accents wherever a literal may hide and Portuguese in an English table.
bash Tests/strings-check.sh >"$work/clean.log" 2>&1 || { cat "$work/clean.log" >&2; fail "the delivered tree has translation defects"; }
tree() {
  rm -rf "$work/tree"
  mkdir -p "$work/tree/Tests"
  cp -R Sources Resources scripts Package.swift "$work/tree/"
  cp Tests/strings-check.sh Tests/swift_literals.py Tests/portuguese-words.txt "$work/tree/Tests/"
}
rejected() { # expected "path:line: message" pattern
  local status=0
  bash "$work/tree/Tests/strings-check.sh" >"$work/defect.log" 2>&1 || status=$?
  [ "$status" = 1 ] || { cat "$work/defect.log" >&2; fail "exit $status instead of 1 for: $1"; }
  grep -Eq "$1" "$work/defect.log" || { cat "$work/defect.log" >&2; fail "no line matching: $1"; }
}
probe="Sources/Beiral/System/Defect.swift"
# 1. A text of the interface without translation.
tree
printf 'import SwiftUI\n\nlet defect = Text("Nobody translated this")\n' >"$work/tree/$probe"
rejected "^$probe:3: text without translation"
# 1, in the list the Settings search reads and in the prompt of its field.
for key in "Main agent: agent order" "Search Settings"; do
tree
python3 - "$work/tree/Resources" "$key" <<'PY'
import pathlib, re, sys
for language in ("en", "pt"):
    path = pathlib.Path(sys.argv[1]) / f"{language}.lproj/Localizable.strings"
    text, count = re.subn(r'(?m)^"' + re.escape(sys.argv[2]) + r'" = .*\n', "", path.read_text())
    assert count == 1
    path.write_text(text)
PY
rejected "^Sources/Beiral/Settings/Settings(Search|Window)\.swift:[0-9]+: text without translation: \"$key\""
done
# 2. A translation nobody uses.
tree
for language in en pt; do
  printf '"Nobody uses this" = "Nobody uses this";\n' >>"$work/tree/Resources/$language.lproj/Localizable.strings"
done
rejected '^Resources/en\.lproj/Localizable\.strings:[0-9]+: translation not used'
# 2, when only Siri uses it.
tree
for language in en pt; do
  grep '^"Open the ${applicationName} history"' "$work/tree/Resources/$language.lproj/AppShortcuts.strings" \
    >>"$work/tree/Resources/$language.lproj/Localizable.strings"
done
rejected '^Resources/en\.lproj/Localizable\.strings:[0-9]+: translation not used: .Open the'
# 3, in Siri's table, when both languages repeat the same placeholder.
tree
sed -i '' 's/^\("Open the .* = ".*\)";$/\1 ${applicationName}";/' "$work/tree/Resources/"{en,pt}.lproj/AppShortcuts.strings
rejected '^Resources/pt\.lproj/AppShortcuts\.strings:[0-9]+: specifiers differ'
# 3. Specifiers that differ between the languages.
tree
python3 - "$work/tree/Resources/pt.lproj/Localizable.strings" <<'PY'
import pathlib, re, sys
path = pathlib.Path(sys.argv[1])
text, count = re.subn(r'(?m)^("[^"\n]*%lld[^"\n]*" = "[^"\n]*?)%lld', r'\1%@', path.read_text(), count=1)
assert count == 1
path.write_text(text)
PY
rejected '^Resources/pt\.lproj/Localizable\.strings:[0-9]+: specifiers differ'
# 3, when both languages agree with each other and not with the code, and when one argument is read twice.
for row in "count|%lld %@|%lld %@" "name|%@ %@|%1\$@ %1\$@" "files|\${files}|\${files} \${files}"; do
  tree
  IFS='|' read -r case english portuguese <<<"$row"
  case "$case" in
    count) key='%@ %lld' ;;
    name) key='%@ %@' ;;
    files) key='${files}' ;;
  esac
  if [ "$case" = files ]; then printf 'import AppIntents\nlet defect = Summary("\\(\\.$files)")\n'
  else printf 'let defect = String(localized: "\\(name) \\(count)")\n'; fi >"$work/tree/$probe"
  for language in en pt; do
    [ "$language" = en ] && value="$english" || value="$portuguese"
    printf '"%s" = "%s";\n' "$key" "$value" >>"$work/tree/Resources/$language.lproj/Localizable.strings"
  done
  rejected "^Resources/pt\.lproj/Localizable\.strings:[0-9]+: specifiers differ in '${key/\$\{/\\$\\{}'"
done
# 1, when only Siri's table has the text.
tree
for language in en pt; do
  printf '"Only Siri says this" = "Only Siri says this";\n' >>"$work/tree/Resources/$language.lproj/AppShortcuts.strings"
done
printf 'import SwiftUI\n// phrases: [\nlet defect = Text("Only Siri says this")\n' >"$work/tree/$probe"
rejected "^$probe:3: text without translation"
# 1, the other way around: a phrase of Siri that only the interface's table has.
tree
for language in en pt; do
  grep '^"Open the ${applicationName} history"' "$work/tree/Resources/$language.lproj/AppShortcuts.strings" \
    >>"$work/tree/Resources/$language.lproj/Localizable.strings"
  sed -i '' '/^"Open the ${applicationName} history"/d' "$work/tree/Resources/$language.lproj/AppShortcuts.strings"
done
rejected '^Sources/Beiral/System/Intents\.swift:[0-9]+: text without translation'
# 4. Accented Portuguese outside the translations.
tree
printf 'let defect = "Configura\xc3\xa7\xc3\xa3o"\n' >"$work/tree/$probe"
rejected "^$probe:1: Portuguese outside the translations"
# 4, without accents: a menu item, a branch of a ternary and the argument of a helper function.
for defect in 'let defect = NSMenuItem(title: "Abrir pasta", action: nil, keyEquivalent: "")' \
              'let defect = Text(cond ? String("x") : "Abrir pasta")' \
              'let defect = pill("Abrir pasta", .red)' \
              'let defect = #"Result: \#(String(format: "(%@", "Abrir pasta"))"#'; do
  tree
  printf '%s\n' "$defect" >"$work/tree/$probe"
  rejected "^$probe:1: Portuguese outside the translations \(abrir, pasta\)"
done
# 4, in the English table, also with a word that English shares.
for value in "Não permitir" "Mover"; do
tree
python3 - "$work/tree/Resources/en.lproj/Localizable.strings" "$value" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
assert text.count('"Deny" = "Deny";') == 1
path.write_text(text.replace('"Deny" = "Deny";', f'"Deny" = "{sys.argv[2]}";'))
PY
rejected '^Resources/en\.lproj/Localizable\.strings:[0-9]+: Portuguese in the English table'
done
echo "ok - each translation defect is rejected"

# C23: the old area names are gone from both languages, and the three areas have their names.
python3 - <<'PY'
import json, re, subprocess, sys
from pathlib import Path

def table(path):
    return json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)]))

bad = []
for path in sorted(Path("Resources").rglob("*.strings")):
    for key, value in table(path).items():
        for text in (key, value):
            if re.search(r"\b(nook|tray|pockets?)\b", text, re.I):
                bad.append(f"{path}: {text}")
english, portuguese = table("Resources/en.lproj/Localizable.strings"), table("Resources/pt.lproj/Localizable.strings")
for key, expected in (("Home", "Início"), ("Shelf", "Bandeja"), ("Basket", "Cesta")):
    if english.get(key) != key or portuguese.get(key) != expected:
        bad.append(f"area {key}: en={english.get(key)!r} pt={portuguese.get(key)!r}")
if bad:
    sys.exit("not ok - area names\n" + "\n".join(bad))
PY
echo "ok - area names are Home, Shelf and Basket"

# C14: every Portuguese text is one that 0.66 (the first commit of this repository) showed.
python3 Tests/portuguese-baseline.py || fail "portuguese text differs from 0.66"
baseline() { # expected message, after the change already made to the clone
  cp Tests/portuguese-baseline.py Tests/swift_literals.py "$work/clone/Tests/"
  if (cd "$work/clone" && python3 Tests/portuguese-baseline.py) >"$work/baseline.log" 2>&1; then fail "accepted: $1"; fi
  grep -q "$1" "$work/baseline.log" || { cat "$work/baseline.log" >&2; fail "no line matching: $1"; }
}
# A preposition that changes the meaning is not the gender of the new name; without the history there is nothing to compare.
git clone -q "file://$(git rev-parse --path-format=absolute --git-common-dir)" "$work/clone"
git -C "$work/clone" checkout -q "$(git rev-parse HEAD)"
sed -i '' 's/" = "na Bandeja";/" = "da Bandeja";/' "$work/clone/Resources/pt.lproj/Localizable.strings"
baseline "'da Bandeja', 0.66 showed"
rm -rf "$work/clone"
git clone -q --depth 1 "file://$(git rev-parse --path-format=absolute --git-common-dir)" "$work/clone"
baseline "shallow clone"
echo "ok - portuguese text matches 0.66 except renamed areas"

# The built app.
BEIRAL_SIGN_IDENTITY=- ./scripts/build.sh >"$work/build.log" 2>&1 || { tail -40 "$work/build.log" >&2; fail "build.sh"; }
app="build/Beiral.app"
binary="$app/Contents/MacOS/Beiral"

# C12: what the built bundle resolves in each language is that language's table.
"$binary" --resolve-strings -AppleLanguages "(en)" >"$work/en.json"
"$binary" --resolve-strings -AppleLanguages "(pt-PT)" >"$work/pt.json"
python3 - "$work" <<'PY'
import json, subprocess, sys
from pathlib import Path

work, bad = Path(sys.argv[1]), []
for language in ("en", "pt"):
    report = json.loads((work / f"{language}.json").read_text())
    if report["language"] != language:
        bad.append(f"asked for {language}, the bundle chose {report['language']!r}")
    for name in ("Localizable", "InfoPlist", "AppShortcuts", "ServicesMenu"):
        source = Path(f"Resources/{language}.lproj/{name}.strings")
        expected = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(source)]))
        resolved = report["tables"].get(name, {})
        for key, value in expected.items():
            if resolved.get(key) != value:
                bad.append(f"{language} {name} {key!r}: {resolved.get(key)!r} instead of {value!r}")
        if set(resolved) != set(expected):
            bad.append(f"{language} {name}: {len(resolved)} keys resolved, {len(expected)} in the table")
if bad:
    sys.exit("\n".join(bad[:40]))
PY
echo "ok - built app resolves both languages"

# C15: permissions, document types, Services menu and Siri phrases, in both languages inside the bundle.
python3 - "$app" <<'PY'
import json, plistlib, subprocess, sys
from pathlib import Path

app, bad = Path(sys.argv[1]), []

def table(language, name):
    path = app / f"Contents/Resources/{language}.lproj/{name}.strings"
    if not path.is_file():
        bad.append(f"missing {path}")
        return {}
    return json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)]))

info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
if info.get("CFBundleDevelopmentRegion") != "en":
    bad.append("the development region is not en")
needed = [key for key in info if key.endswith("UsageDescription")]
needed += [kind["CFBundleTypeName"] for kind in info.get("CFBundleDocumentTypes", [])]
needed += [kind["UTTypeDescription"] for name in ("UTExportedTypeDeclarations", "UTImportedTypeDeclarations")
           for kind in info.get(name, []) if "UTTypeDescription" in kind]
services = [service["NSMenuItem"]["default"] for service in info.get("NSServices", [])]
if services != ["Save to Beiral History", "Add to Beiral Shelf"]:
    bad.append(f"services: {services}")
for language in ("en", "pt"):
    strings = table(language, "InfoPlist")
    bad += [f"{language} InfoPlist has no {key!r}" for key in needed if not strings.get(key)]
    if len(table(language, "AppShortcuts")) < 6:
        bad.append(f"{language} has no Siri phrases")
if [table("en", "ServicesMenu").get(s) for s in services] != ["Save to Beiral History", "Add to Beiral Shelf"]:
    bad.append("English Services menu")
if [table("pt", "ServicesMenu").get(s) for s in services] != ["Salvar no histórico do Beiral",
                                                             "Adicionar à Bandeja do Beiral"]:
    bad.append("Portuguese Services menu")
if bad:
    sys.exit("\n".join(bad))
PY
echo "ok - system-facing strings ship in both languages"

# C16: the Share extension carries both languages and macOS resolves them by the same rule.
appex="$app/Contents/PlugIns/BeiralShare.appex"
for language in en pt; do
  [ -s "$appex/Contents/Resources/$language.lproj/Localizable.strings" ] || fail "the extension has no $language.lproj"
done
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleDevelopmentRegion' "$appex/Contents/Info.plist")" = en ] \
  || fail "the extension's development region is not en"
cat >"$work/resolve.swift" <<'SWIFT'
import Foundation
let bundle = Bundle(path: CommandLine.arguments[1])!
let cases = [(["de-DE"], "en"), (["pt-PT", "en"], "pt"), (["fr-FR", "pt-BR"], "pt"), (["en-US", "pt-BR"], "en")]
for (system, expected) in cases {
    let chosen = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: system).first
    if chosen != expected { print("\(system): \(chosen ?? "-") instead of \(expected)"); exit(1) }
}
SWIFT
swift "$work/resolve.swift" "$appex" || fail "the extension resolves another language"
echo "ok - share extension ships both languages"
