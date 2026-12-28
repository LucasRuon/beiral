#!/usr/bin/env bash
# The translations check. English is the key in the code and Resources/{en,pt}.lproj hold both languages.
# Exits 1, pointing at file and line, when:
#   - a text of the interface has no translation
#   - a translation is not used
#   - the specifiers (%@, %lld) differ between the languages
#   - an accented Portuguese letter or a Portuguese word (Tests/portuguese-words.txt) is left outside the Portuguese
#     tables: in a literal of the code that is not a key, or in an English value (exceptions listed below)
set -euo pipefail
cd "$(dirname "$0")/.."
export PYTHONDONTWRITEBYTECODE=1
python3 - <<'PY'
import json
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

sys.path.insert(0, "Tests")
from swift_literals import SPECIFIER, code_only, every_literal, literals, parts, placeholders

LANGUAGES = ("en", "pt")
errors = []

# Portuguese that is data or an identifier rather than interface text: {file: (literals as written, ...)}.
EXCEPTIONS = {}


def allow(reason, files):
    """`reason` documents the group; a literal is only excused in the file it is listed under."""
    for path, listed in files.items():
        EXCEPTIONS[path] = EXCEPTIONS.get(path, ()) + tuple(listed)


allow("search aliases: the history filters accept both languages, whatever the interface speaks (AC 18)", {
    "Sources/Beiral/Clipboard/ClipSearch.swift": (
        '"tipo"', '"quando"', '"categoria"', '"texto"', '"textos"', '"cor"', '"cores"', '"imagem"', '"imagens"',
        '"foto"', '"arquivo"', '"arquivos"', '"sensível"', '"sensivel"', '"sensiveis"', '"senha"', '"senhas"',
        '"hoje"', '"ontem"', '"semana"', '"mes"', '"mês"'),
    "Sources/Beiral/Capture/CaptureHistory.swift": ('"hoje"', '"ontem"'),
})
allow("data chosen by the interface language: the Portuguese half of a file name or placeholder (AC 21, AC 22)", {
    "Sources/Beiral/Capture/CaptureOutput.swift": (
        '"Captura {data} às {hora}"', '"Gravação {data} às {hora}"', '"{hora}"'),
    "Sources/Beiral/Clipboard/ClipBackup.swift": ('"historico"',),
    "Sources/Beiral/Messages/VoiceNote.swift": ('"Nota de voz "',),
})
allow("each language is named in itself in the picker", {
    "Sources/Beiral/Settings/LanguageRows.swift": ('"Português"',),
})
allow("values saved in the preferences: they never change, only their labels are translated (AC 16)", {
    "Sources/Beiral/Agents/AgentUsageViews.swift": ('"Custo"', '"Barras"', '"Linha"', '"Área"'),
    "Sources/Beiral/Clipboard/ClipboardHistory.swift": ('"iPhone ou iPad"',),
})
# The old name is assembled here: it may only be written where the plan keeps it.
OLD = "Meu" + "Notch"
allow("matched in other people's text: passwords, one-use links and device names", {
    "Sources/Beiral/Clipboard/ClipOCR.swift": (r'''#"\b(senha|password|passwd|pwd|passcode)\b\s*[:=]\s*\S{3,}"#''',),
    "Sources/Beiral/Clipboard/LinkSafety.swift": ('"redefinir"', '"recuperar"', '"ativar"'),
    "Sources/Beiral/Activities/BluetoothMonitor.swift": ('"teclado"',),
})
allow("files and folders already on the disk or inside a backup: renaming them would lose the data", {
    "Sources/Beiral/Agents/AgentHistory.swift": ('"agentes-uso-diario"', '"agentes-concluidas"'),
    "Sources/Beiral/Capture/CaptureSettings.swift": ('"Capturas"', '"captura-temporaria"', '"Beiral/Capturas"'),
    "Sources/Beiral/Capture/Recording/RecordingFiles.swift": (
        '"Gravacoes"', '"Beiral/Gravacoes"', r'"trecho-%03d.mp4"', '"eventos.json"'),
    "Sources/Beiral/Capture/VideoEditor/VideoEditorViews.swift": ('"cortes"',),
    "Sources/Beiral/Clipboard/ClipArchive.swift": (
        '"historico.cifrado"', '"historico.corrompido.cifrado"', '"imagens-cifradas"', '"historico.json"',
        '"historico.corrompido.json"', '"imagens"', '"historico.ilegivel.cifrado"', '"historico.antigo.cifrado"'),
    "Sources/Beiral/Clipboard/ClipBackup.swift": (
        '"anexos"', r'"anexos/\(item.id.uuidString)-\(suffix)"', '"imagem"', '"formatacao.rtf"', '"formatacao.html"',
        '"previa-link"', '".formato"', '".previa"'),
    "Sources/Beiral/Clipboard/ClipPasteboard.swift": ('".formato"',),
    "Sources/Beiral/Clipboard/ClipboardHistory.swift": ('".formato"', '".previa"'),
    "Sources/Beiral/Media/MusicVisual.swift": ('"visualizacao.gif"',),
    "Sources/Beiral/Messages/MessageNotice.swift": ('"Anexos"',),
    "Sources/Beiral/Messages/VoiceNote.swift": ('"Notas de voz"',),
    "Sources/Beiral/System/Rename.swift": ('"captura-temporaria"', '"Capturas"'),
})
allow("identifiers never shown: Keychain, queues, preference keys, URL scheme, temporary files and test domains", {
    "Sources/Beiral/Activities/EventCountdown.swift": ('"teste"',),
    "Sources/Beiral/Capture/Recording/ScreenRecorder.swift": ('"com.lucasruon.Beiral.gravacao"',),
    "Sources/Beiral/Capture/SystemShortcuts.swift": ('"com.lucasruon.Beiral.teste.symbolichotkeys"',),
    "Sources/Beiral/Capture/TextCapture.swift": ('"com.lucasruon.Beiral.texto-da-captura"',),
    "Sources/Beiral/Capture/VideoEditor/VideoExport.swift": (
        r'"beiral-exportar-\(UUID().uuidString).\(dest.pathExtension)"',),
    "Sources/Beiral/Clipboard/ClipLinkPreview.swift": ('"Beiral-PreviaInterativa"',),
    "Sources/Beiral/Clipboard/ClipOCR.swift": ('"com.lucasruon.Beiral.imagem"',),
    "Sources/Beiral/Clipboard/ClipSealer.swift": (
        f'"{OLD.lower()}-historico"', '"com.lucasruon.Beiral.historico"', '"chave"', '"chave-teste-"'),
    "Sources/Beiral/Clipboard/ClipShare.swift": ('"Beiral-compartilhar"',),
    "Sources/Beiral/Settings/SettingsText.swift": ('"ajustes-do-beiral"',),
    "Sources/Beiral/System/Intents.swift": (r'"Beiral-atalhos-\(UUID().uuidString)"',),
    "Sources/Beiral/System/Rename.swift": (f'"com.lucasruon.{OLD}.historico"', '".teste"'),
    "Sources/Beiral/Tray/Archive.swift": ('"itens"',),
    "Sources/Beiral/Tray/FileConverter.swift": (r'"parte\(i).pdf"', r'"entrada-\(UUID().uuidString).png"'),
    "Sources/Beiral/Tray/VideoDownloader.swift": ('"convertido.mp4"',),
    "Sources/Beiral/Tray/VideoTrim.swift": ('"Beiral-corte"', '"corte.mp4"', '"corte"'),
})

# English values that are Portuguese on purpose: {key: reason}.
ENGLISH_EXCEPTIONS = {}

def specifiers(text):
    """The arguments a text reads, as (position, type), and its ${placeholders}."""
    found = re.findall(r"%%|" + SPECIFIER, text)
    found = [f for f in found if f != "%%"]
    read = set()
    for index, item in enumerate(found):
        positional = re.match(r"%(\d+)\$", item)
        read.add((int(positional[1]) if positional else index + 1, re.sub(r"\d+\$", "", item)))
    return read, sorted(re.findall(r"\$\{\w+\}", text))


def table(path):
    """{key: (value, line)} of a .strings file."""
    if not path.is_file():
        errors.append(f"{path}:1: the translation table is missing")
        return {}
    values = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)]))
    lines = {}
    for number, line in enumerate(path.read_text().splitlines(), 1):
        match = re.match(r'\s*"((?:[^"\\]|\\.)*)"\s*=', line)
        if match:
            key = "".join(parts('"' + match[1].replace("\\U", "\\u") + '"'))
            lines[key] = number
    return {key: (value, lines.get(key, 1)) for key, value in values.items()}


# Where a literal is a text of the interface (and therefore a key of Localizable).
VIEWS = (r"(?:Text|Button|Label|Toggle|Picker|Section|TextField|SecureField|Menu|Stepper|Slider|GroupBox|Link|"
         r"LabeledContent|DisclosureGroup|ProgressView|ContentUnavailableView|DatePicker|ColorPicker|"
         r"CommandMenu|Window)")
MODIFIERS = r"\.(?:help|accessibilityLabel|accessibilityHint|accessibilityValue|navigationTitle|alert|confirmationDialog)"
CALLS = rf"(?:\b{VIEWS}|{MODIFIERS})\s*\(\s*"
STRING = r'"(?:[^"\\\n]|\\\([^()\n]*(?:\([^()\n]*\))?[^()\n]*\)|\\.)*"'
CONTEXTS = [re.compile(pattern + r"$") for pattern in (
    r"String\s*\(\s*localized:\s*",
    r"(?:LocalizedStringResource|LocalizedStringKey|IntentDescription|Summary)\s*\(\s*",
    r":\s*(?:LocalizedStringResource|LocalizedStringKey)\s*=\s*",
    r"(?:\bshortTitle:|\bParameter\s*\(\s*title:|DisplayRepresentation\s*\(\s*title:|\bphrases:\s*\[)\s*",
    CALLS,
    r"\.searchable\s*\([^{}\n]*\bprompt:\s*",
    CALLS + r'[^"(){}\n]*(?:\([^"()\n]*\))?[^"(){}\n]*\?\s*',
    CALLS + r'[^"{}\n]*\?\s*' + STRING + r"\s*:\s*",
)]


# A symbol name chosen by a condition inside a view's call is not a text.
SYMBOL = re.compile(r"\b(?:systemImage|systemName|image):[^,()\n]*$")


# The phrases Siri hears, searched in code_only().
PHRASES = re.compile(r"\bphrases:\s*\[[^\]]*\]")

# Every literal of a list of resources is a key, wherever it sits in the list (the search of the Settings).
RESOURCES = re.compile(r"->\s*\[LocalizedStringResource\]\s*\{.*?\n    \}", re.S)


def has_words(segments):
    return any(c.isalpha() for c in "".join(segments))


def words(text):
    """The words of a text, without accents or case; camelCase is split and format specifiers are not words."""
    text = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", re.sub(SPECIFIER, " ", text))
    text = "".join(c for c in unicodedata.normalize("NFD", text) if not unicodedata.combining(c))
    return [word.lower() for word in re.findall(r"[A-Za-z]+", text)]


VOCABULARY = {word for line in Path("Tests/portuguese-words.txt").read_text().splitlines()
              if not line.startswith("#") for word in line.split()}


def check_target(sources, resources, extra=()):
    tables = {language: table(Path(resources) / f"{language}.lproj" / "Localizable.strings")
              for language in LANGUAGES}
    keys = set(tables["en"]) | set(tables["pt"])
    # Siri phrases live in AppShortcuts.strings: the same literals must be there.
    phrases = set()
    for name in extra:
        for language in LANGUAGES:
            path = Path(resources) / f"{language}.lproj" / f"{name}.strings"
            found = table(path)
            tables.setdefault(name, {})[language] = found
            phrases |= set(found)
    keys_or_phrases = keys | phrases
    # What the code says, and the part of it that Siri hears: each table is used only by its own.
    said, heard = (set(), []), (set(), [])
    for path in sorted(Path(sources).rglob("*.swift")):
        src = path.read_text()
        if "import AppIntents" in src:
            src = placeholders(src)
        lists = [match.span() for match in RESOURCES.finditer(src)]
        spoken = [match.span() for match in PHRASES.finditer(code_only(src))]
        for start, raw in every_literal(src):
            # Siri reads its phrases only in AppShortcuts.strings, and the interface its texts only in Localizable.strings.
            siri = any(a <= start < b for a, b in spoken)
            read, (plain, patterns) = (phrases, heard) if siri else (keys, said)
            segments = parts(raw)
            line = src.count("\n", 0, start) + 1
            if len(segments) == 1:
                plain.add(segments[0])
                matches = segments[0] in keys_or_phrases
                shown = segments[0] in read
            else:
                pattern = re.compile(("(?:" + SPECIFIER + ")").join(
                    re.escape(s.replace("%", "%%")) for s in segments), re.S)
                patterns.append(pattern)
                matches = any(pattern.fullmatch(key) for key in keys_or_phrases)
                shown = any(pattern.fullmatch(key) for key in read)
            prefix = src[max(0, start - 240):start]
            found = sorted({word for segment in segments for word in words(segment)} & VOCABULARY)
            if found and not matches and raw not in EXCEPTIONS.get(str(path), ()):
                errors.append(f"{path}:{line}: Portuguese outside the translations ({', '.join(found)}): {raw}")
            symbol = SYMBOL.search(prefix)
            if has_words(segments) and not shown and not symbol and (
                    any(c.search(prefix) for c in CONTEXTS)
                    or siri or (any(a <= start < b for a, b in lists) and not re.search(r"defaultValue:\s*$", prefix))):
                errors.append(f"{path}:{line}: text without translation: {raw}")

    for name in extra:
        for language in LANGUAGES:
            path = Path(resources) / f"{language}.lproj" / f"{name}.strings"
            for key, (_, line) in sorted(tables[name][language].items()):
                if key not in heard[0] and not any(p.fullmatch(key) for p in heard[1]):
                    errors.append(f"{path}:{line}: translation not used: {key!r}")

    for language in LANGUAGES:
        other = "pt" if language == "en" else "en"
        path = Path(resources) / f"{language}.lproj" / "Localizable.strings"
        for key, (value, line) in sorted(tables[language].items()):
            if not value.strip() and key.strip():
                errors.append(f"{path}:{line}: empty translation of {key!r}")
            if key not in tables[other]:
                errors.append(f"{path}:{line}: {key!r} has no translation in {other}.lproj")
            if key not in said[0] and not any(p.fullmatch(key) for p in said[1]):
                errors.append(f"{path}:{line}: translation not used: {key!r}")

    # A key made of a literal carries the arguments; a symbolic key leaves them to the two values.
    for key, (english, _) in sorted(tables["en"].items()):
        if key not in tables["pt"]:
            continue
        portuguese, line = tables["pt"][key]
        expected = specifiers(key) if any(specifiers(key)) else specifiers(english)
        for language, value, number in (("en", english, tables["en"][key][1]), ("pt", portuguese, line)):
            if specifiers(value) != expected:
                path = Path(resources) / f"{language}.lproj" / "Localizable.strings"
                errors.append(f"{path}:{number}: specifiers differ in {key!r}")


check_target("Sources/Beiral", "Resources", extra=("AppShortcuts",))
check_target("Sources/BeiralShare", "Resources/Share")

# The tables the system reads: the same keys in both languages.
for name in ("InfoPlist", "ServicesMenu", "AppShortcuts"):
    tables = {language: table(Path("Resources") / f"{language}.lproj" / f"{name}.strings") for language in LANGUAGES}
    for language in LANGUAGES:
        other = "pt" if language == "en" else "en"
        for key, (value, line) in sorted(tables[language].items()):
            path = f"Resources/{language}.lproj/{name}.strings"
            if key not in tables[other]:
                errors.append(f"{path}:{line}: {key!r} has no translation in {other}.lproj")
            elif specifiers(value) != specifiers(key if name == "AppShortcuts" else tables[other][key][0]):
                errors.append(f"{path}:{line}: specifiers differ in {key!r}")

# The English tables are English: no accented letter and no Portuguese word in a value.
# Portuguese words that English also writes: alone, they are a text nobody translated.
SHARED = {"cores", "grande", "grave", "mover", "sim", "vista"}
ACCENT = re.compile("[ãõçáéíóúâêôàÃÕÇÁÉÍÓÚÂÊÔÀ]")


for path in sorted(Path("Resources").rglob("en.lproj/*.strings")):
    for key, (value, line) in sorted(table(path).items()):
        written = set(words(value))
        found = sorted(written & VOCABULARY or (written if written <= SHARED else set()))
        if (found or ACCENT.search(unicodedata.normalize("NFC", value))) and key not in ENGLISH_EXCEPTIONS:
            errors.append(f"{path}:{line}: Portuguese in the English table: {key!r} = {value!r}")

# Accented Portuguese outside the translations. Comments are not text.
def excused(path, text):
    for literal in EXCEPTIONS.get(str(path), ()):
        text = text.replace(literal, "")
    return text


for path in sorted(Path("Sources").rglob("*.swift")):
    src = path.read_text()
    for start, raw in literals(src):
        first = src.count("\n", 0, start) + 1
        for offset, line in enumerate(raw.split("\n")):
            if ACCENT.search(excused(path, unicodedata.normalize("NFC", line))):
                errors.append(f"{path}:{first + offset}: Portuguese outside the translations: {line.strip()}")
others = [Path("Package.swift"), Path("Resources/Info.plist"), Path("Resources/Share/Info.plist"),
          Path("Resources/Beiral.entitlements"), *sorted(Path("scripts").glob("*"))]
for path in others:
    if not path.is_file() or path.name == ".DS_Store":
        continue
    text = path.read_text()
    if path.suffix == ".swift":
        lines = []
        for start, raw in literals(text):
            lines.append((text.count("\n", 0, start) + 1, raw))
    else:
        comment = re.compile(r"^\s*#.*$" if path.suffix in (".sh", "") else r"$^")
        lines = [(n, comment.sub("", line)) for n, line in enumerate(text.splitlines(), 1)]
    for number, line in lines:
        if ACCENT.search(excused(path, unicodedata.normalize("NFC", line))):
            errors.append(f"{path}:{number}: Portuguese outside the translations: {line.strip()}")

if errors:
    print(*errors, sep="\n", file=sys.stderr)
    sys.exit(1)
print("ok - translations are complete")
PY
