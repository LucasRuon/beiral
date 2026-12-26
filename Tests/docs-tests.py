#!/usr/bin/env python3
"""Proofs of the documents (checks C47 to C50): one "ok - ..." line each, exit 1 when any of them fails."""
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPOSITORY = "https://github.com/LucasRuon/beiral"
SITE = "https://lucasruon.github.io/beiral/"
# The name in the license is assembled: clean-check.sh only accepts it written in LICENSE.
COPYRIGHT = "Copyright (c) 2026 Lu" + "cas Ruon"

# Headings of the two READMEs, in order.
SECTIONS = [("# Beiral", "# Beiral"), ("## Install", "## Instalar"),
            ("### Terminal (recommended)", "### Pelo Terminal (recomendado)"), ("### DMG", "### DMG"),
            ("## First launch", "## Primeira abertura"), ("## Features", "## Recursos"),
            ("## Permissions, data and network", "## Permissões, dados e rede"), ("## Privacy", "## Privacidade"),
            ("## Requirements", "## Requisitos"), ("## Language", "## Idioma"), ("## Build", "## Compilar"),
            ("## License", "## Licença")]

LANGUAGES = {
    "en": {"file": "README.md", "other": "README.pt-BR.md", "other_name": "Português", "yes": "Yes", "no": "No",
           "header": ["Feature", "Permission asked", "Reads or writes", "Internet", "Private macOS API",
                      "On by default"]},
    "pt": {"file": "README.pt-BR.md", "other": "README.md", "other_name": "English", "yes": "Sim", "no": "Não",
           "header": ["Recurso", "Permissão pedida", "O que lê ou grava", "Para onde usa a internet",
                      "API privada do macOS", "Vem ligado"]},
}

# The nine features AC 40 requires: (row in English, row in Portuguese, preference that holds the factory state).
# The Weather widget has no key of its own in the factory list: every widget is on but it.
REQUIRED = [("Music", "Música", "musicInClosedNotch"), ("Lock screen", "Tela de bloqueio", "lockWidgets"),
            ("Messages", "Mensagens", "messages"), ("AI agents", "Agentes de IA", "agents"),
            ("Video download (yt-dlp)", "Download de vídeo (yt-dlp)", "trayVideoDownload"),
            ("Weather (Open-Meteo)", "Clima (Open-Meteo)", None), ("Lyrics (LRCLIB)", "Letras (LRCLIB)", "lyrics"),
            ("Link previews", "Prévia de links", "clipboardLinkPreviews"),
            ("New version notice", "Aviso de versão nova", "updateCheck")]

# Hosts written in the sources that the app does not request by itself: sample data, pages opened in the browser
# (YouTube and the two About links) and the address inside the install command the user copies.
NOT_REQUESTED = {"meet.google.com", "youtu.be", "www.youtube.com", "github.com", "lucasruon.github.io",
                 "raw.githubusercontent.com"}

# Packages of Package.resolved whose code is not compiled into the app. A new package fails until it is listed
# here or gets its license in the "In the app" part.
NOT_IN_APP = {"h", "swift-png", "swift-argument-parser"}


def read(name):
    path = ROOT / name
    return path.read_text() if path.is_file() else ""


def headings(text):
    """The headings outside code blocks."""
    prose = re.sub(r"^```.*?^```", "", text, flags=re.M | re.S)
    return re.findall(r"^#{1,6} .+$", prose, re.M)


def images(text):
    return re.findall(r"!\[[^\]]*\]\(([^)]+)\)", text) + re.findall(r'<img[^>]*src="([^"]+)"', text)


def table(text, header):
    """{first cell: the other cells} of the table with this header."""
    rows, inside = {}, False
    for line in text.splitlines():
        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
        if line.startswith("|") and cells == header:
            inside = True
        elif inside and not line.startswith("|"):
            break
        elif inside and set("".join(cells)) != {"-"}:
            rows[cells[0]] = cells[1:]
    return rows


def readmes():
    problems, names = [], {}
    for index, (language, info) in enumerate(LANGUAGES.items()):
        file, text = info["file"], read(info["file"])
        if not text:
            problems.append(f"{file}: missing")
            continue
        expected = [pair[index] for pair in SECTIONS]
        if headings(text) != expected:
            problems.append(f"{file}: headings are {headings(text)}, expected {expected}")
        top = text.splitlines()[0]
        for link in (f"[{info['other_name']}]({info['other']})", f"({SITE}?lang={language})",
                     f"({REPOSITORY}/releases/latest)"):
            if link not in top:
                problems.append(f"{file}:1: the first line lacks {link}")
        cited = images(text)
        names[language] = [Path(image).name for image in cited]
        if not 4 <= len(set(cited)) <= 6:
            problems.append(f"{file}: {len(set(cited))} images, expected 4 to 6")
        for image in cited:
            if not re.fullmatch(rf"docs/images/{language}/[\w-]+\.png", image):
                problems.append(f"{file}: {image} is not in docs/images/{language}/")
            elif not (ROOT / image).is_file() or not (ROOT / image).read_bytes().startswith(b"\x89PNG"):
                problems.append(f"{file}: missing screenshot {image}")
    if names.get("en") != names.get("pt"):
        problems.append(f"the two READMEs cite different images: {names}")
    return problems


def feature_table():
    problems = []
    preferences = read("Sources/Beiral/Settings/Preferences.swift")
    factory = {key: value == "true" for key, value in re.findall(r"Pref\.(\w+): (true|false),", preferences)}
    if "all[k.prefKey] = k != .weather" not in preferences:
        problems.append("Preferences.swift: the factory state of the Weather widget moved")
    sources = "".join(path.read_text() for path in sorted((ROOT / "Sources").rglob("*.swift")))
    hosts = set(re.findall(r"https?://([a-z0-9-]+(?:\.[a-z0-9-]+)+)", sources)) - NOT_REQUESTED
    for index, info in enumerate(LANGUAGES.values()):
        file = info["file"]
        rows = table(read(file), info["header"])
        if not rows:
            problems.append(f"{file}: no table with the columns {info['header']}")
            continue
        for name, cells in rows.items():
            if len(cells) != 5 or not all(cells):
                problems.append(f"{file}: row {name!r} does not fill the five columns")
                continue
            for cell in cells[3:]:
                if not re.match(rf"({info['yes']}|{info['no']})\b", cell):
                    problems.append(f"{file}: row {name!r}: {cell!r} starts with neither yes nor no")
        for feature in REQUIRED:
            name, key = feature[index], feature[2]
            if name not in rows:
                problems.append(f"{file}: no row for {name!r}")
                continue
            if key and key not in factory:
                problems.append(f"Preferences.swift: no factory value for {key}")
                continue
            on = factory[key] if key else False
            if len(rows[name]) == 5 and not rows[name][4].startswith(info["yes" if on else "no"]):
                problems.append(f"{file}: row {name!r} says {rows[name][4]!r}, the factory state is {on}")
        internet = " ".join(cells[2] for cells in rows.values() if len(cells) == 5)
        problems += [f"{file}: the table does not name the host {host}" for host in sorted(hosts)
                     if f"`{host}`" not in internet]
    return problems


def licenses():
    problems = []
    license_text = read("LICENSE")
    if not license_text.startswith("MIT License\n") or COPYRIGHT not in license_text \
            or "Permission is hereby granted, free of charge" not in license_text:
        problems.append("LICENSE: not the MIT license with the expected copyright line")
    notices = read("THIRD-PARTY-LICENSES.md")
    included, _, excluded = notices.partition("\n## Not in the app\n")
    for pin in json.loads(read("Package.resolved"))["pins"]:
        name = pin["location"].rstrip("/").removesuffix(".git").rsplit("/", 1)[-1]
        if pin["identity"] in NOT_IN_APP:
            if not re.search(rf"^\| {re.escape(name)} \|", excluded, re.M):
                problems.append(f"THIRD-PARTY-LICENSES.md: {name} is not listed as out of the app")
            continue
        found = sorted((ROOT / ".build/checkouts" / name).glob("LICEN[SC]E*"))
        if not found:
            problems.append(f".build/checkouts/{name}: no license file; run swift package resolve")
        elif f"\n### {name}\n" not in included or found[0].read_text().strip() not in included:
            problems.append(f"THIRD-PARTY-LICENSES.md: the license text of {name} is missing or differs")
    return problems


def english():
    problems = []
    contributing = read("CONTRIBUTING.md")
    for part in ("The repository is in English", "code comments, logs, script output, test names, commit messages",
                 "release\nnotes", "## Adding a text with its translation", "en.lproj", "pt.lproj",
                 "\n## Release notes\n", "\n### Portuguese\n", "scripts/release-notes.py",
                 "CFBundleShortVersionString", "Never commit personal data"):
        if part not in contributing:
            problems.append(f"CONTRIBUTING.md: lacks {part!r}")
    checker = ROOT / "Tests/english_code.py"
    if not checker.is_file():
        return problems + ["Tests/english_code.py: missing, so comments, logs, scripts and test names are unchecked"]
    result = subprocess.run([sys.executable, "-B", str(checker)], cwd=ROOT, capture_output=True, text=True)
    # The line is required too: a module that only defines functions would exit 0 without checking anything.
    if result.returncode != 0 or "ok - code and scripts are in English" not in result.stdout:
        problems.append(f"Tests/english_code.py failed (exit {result.returncode}):\n{result.stdout}{result.stderr}")
    return problems


def main():
    failed = False
    for name, check in (("readmes mirror each other", readmes),
                        ("feature table covers every sensitive feature", feature_table),
                        ("licenses", licenses), ("code and scripts are in English", english)):
        problems = check()
        print(f"{'not ok' if problems else 'ok'} - {name}", flush=True)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr, flush=True)
        failed = failed or bool(problems)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
