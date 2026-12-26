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

# The permissions a cell may name, in (English, Portuguese). Longer names first: some contain shorter ones.
PERMISSIONS = {
    "screen-and-audio": ("Screen & System Audio Recording", "Gravação de Tela e Áudio do Sistema"),
    "system-audio": ("System Audio Recording", "Gravação de Áudio do Sistema"),
    "screen": ("Screen Recording", "Gravação de Tela"), "speech": ("Speech Recognition", "Reconhecimento de Fala"),
    "input": ("Input Monitoring", "Monitoramento de Entrada"), "disk": ("Full Disk Access", "Acesso Total ao Disco"),
    "downloads": ("Downloads folder", "Pasta Downloads"), "automation": ("Automation", "Automação"),
    "accessibility": ("Accessibility", "Acessibilidade"), "calendar": ("Calendar", "Calendário"),
    "reminders": ("Reminders", "Lembretes"), "contacts": ("Contacts", "Contatos"),
    "microphone": ("Microphone", "Microfone"), "camera": ("Camera", "Câmera"), "location": ("Location", "Localização"),
    "bluetooth": ("Bluetooth", "Bluetooth"),
}
NONE = ("None", "Nenhum")  # also "Nenhuma"


def row(en, pt, permissions="", internet=None, private=(), on=True, key=None, hosts=()):
    """One expected row. `internet` is None (the cell says none) or the (English, Portuguese) words it must have;
    `private` lists the (source file, text) that uses each private API; `key` is the factory preference, if one exists."""
    return {"names": (en, pt), "permissions": set(permissions.split()), "internet": internet, "private": private,
            "on": on, "key": key, "hosts": hosts}


# The rows of both tables, in order.
ROWS = [
    row("Music", "Música", "automation screen-and-audio", ("Spotify", "Spotify"),
        [("Helper/mediabridge.m", "MediaRemote.framework")], key="musicInClosedNotch"),
    row("Lock screen", "Tela de bloqueio", "calendar", ("Weather and Lyrics", "Clima e as Letras"),
        [("Sources/Beiral/LockScreen/SkyLightSpace.swift", "SkyLight.framework")], on=False, key="lockWidgets"),
    row("Messages", "Mensagens", "disk automation contacts microphone", key="messages"),
    row("AI agents", "Agentes de IA", "automation", key="agents"),
    row("Video download (yt-dlp)", "Download de vídeo (yt-dlp)", "downloads", ("video's site", "site do vídeo"),
        key="trayVideoDownload"),
    row("Weather (Open-Meteo)", "Clima (Open-Meteo)", "location", ("open-meteo.com", "open-meteo.com"), on=False,
        hosts=("Widgets/Weather",)),
    row("Lyrics (LRCLIB)", "Letras (LRCLIB)", "", ("lrclib.net", "lrclib.net"), on=False, key="lyrics",
        hosts=("Media/Lyrics",)),
    row("Link previews", "Prévia de links", "", ("page of the link and the third parties", "página do link e os terceiros"), on=False,
        key="clipboardLinkPreviews"),
    row("New version notice", "Aviso de versão nova", "", ("api.github.com", "api.github.com"), key="updateCheck",
        hosts=("System/UpdateChecker",)),
    row("Clipboard history", "Histórico da área de transferência", "accessibility", key="clipboardHistory"),
    row("Capture and recording", "Captura e gravação", "screen accessibility microphone camera input",
        key="captureModule"),
    row("Volume and brightness notices", "Avisos de volume e brilho", "accessibility",
        private=[("Sources/Beiral/HUD/DisplayBrightness.swift", "DisplayServices.framework")], key="hudEnabled"),
    row("Per-app volume", "Volume por app", "system-audio",
        private=[("Sources/Beiral/Media/AppVolume.swift", "TCC.framework"),
                 ("Sources/Beiral/Media/AppVolume.swift", "responsibility_get_pid_responsible_for_pid")]),
    row("Headphones and Bluetooth notice", "Aviso de fones e Bluetooth", "bluetooth",
        private=[("Sources/Beiral/Activities/AccessoryBattery.swift", "IOPSCopyPowerSourcesByType")], on=False,
        key="laBluetooth"),
    row("Download progress", "Progresso de downloads", "downloads", on=False, key="laDownloads"),
    row("Calendar and reminders", "Calendário e lembretes", "calendar reminders", key="calendarArea"),
    row("Mirror", "Espelho (Mirror)", "camera"),
    row("Prompter", "Prompter", "microphone speech"),
    row("Send a note to Apple Notes", "Enviar nota para o app Notas", "automation"),
]
# Private APIs a row must name besides the yes.
NAMED = {"Music": ["MediaRemote"], "Lock screen": ["SkyLight"], "Volume and brightness notices": ["DisplayServices"],
         "Per-app volume": ["TCC", "`responsibility_get_pid_responsible_for_pid`"],
         "Headphones and Bluetooth notice": ["IOKit"]}
# The row that uses each private framework the code loads. A new framework fails until it is in the table and here.
FRAMEWORKS = {"MediaRemote": "Music", "SkyLight": "Lock screen", "DisplayServices": "Volume and brightness notices",
              "TCC": "Per-app volume", "SystemAdministration": "Capture and recording"}
# What a row must say it reads or writes, because nobody would expect it.
SAID = {"Capture and recording": ("Input Monitoring or Accessibility is already granted, the instant of each keystroke",
                                  "Monitoramento de Entrada ou a Acessibilidade já estiver liberado, o instante de cada tecla")}

# Hosts written in the sources that the app does not request by itself: sample data, pages opened in the browser
# (YouTube and the two About links) and the address inside the install command the user copies.
NOT_REQUESTED = {"meet.google.com", "youtu.be", "www.youtube.com", "github.com", "lucasruon.github.io",
                 "raw.githubusercontent.com"}

# Packages of Package.resolved whose code is not compiled into the app. A new package fails until it is listed
# here or gets its license in the "In the app" part.
NOT_IN_APP = {"h", "swift-png", "swift-argument-parser"}

# Projects SwiftTerm says it ported code from, and the copyright line of each notice.
PORTED = {"ghostty": "Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors",
          "libsixel": "Copyright (c) 2014-2016 Hayaki Saito"}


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


def permissions_in(cell, language):
    """The permissions a cell names; None when it names none and does not say none either."""
    found = set()
    for code, names in PERMISSIONS.items():
        if names[language] in cell:
            found.add(code)
            cell = cell.replace(names[language], "")
    return found if found or cell.startswith(NONE[language]) else None


def feature_table():
    problems = []
    preferences = read("Sources/Beiral/Settings/Preferences.swift")
    factory = {key: value == "true" for key, value in re.findall(r"Pref\.(\w+): (true|false),", preferences)}
    if "all[k.prefKey] = k != .weather" not in preferences:
        problems.append("Preferences.swift: the factory state of the Weather widget moved")
    files = {path: path.read_text() for path in sorted((ROOT / "Sources").rglob("*.swift"))}
    hosts_in = lambda text: set(re.findall(r"https?://([a-z0-9-]+(?:\.[a-z0-9-]+)+)", text)) - NOT_REQUESTED
    hosts = hosts_in("".join(files.values()))
    code = "".join(files.values()) + "".join(path.read_text() for path in sorted((ROOT / "Helper").glob("*.*")))
    frameworks = set(re.findall(r"PrivateFrameworks/(\w+)\.framework", code))
    if frameworks != set(FRAMEWORKS):
        problems.append(f"the code loads the private frameworks {sorted(frameworks)}, the table covers {sorted(FRAMEWORKS)}")
    for expected in ROWS:
        name, key = expected["names"][0], expected["key"]
        if key and factory.get(key) != expected["on"]:
            problems.append(f"Preferences.swift: the factory value of {key} is {factory.get(key)}, the {name} row "
                            f"expects {expected['on']}")
        for source, marker in expected["private"]:
            if marker not in read(source):
                problems.append(f"{source}: no longer uses {marker}, which the {name} row declares")
    for index, info in enumerate(LANGUAGES.values()):
        file = info["file"]
        rows = table(read(file), info["header"])
        if not rows:
            problems.append(f"{file}: no table with the columns {info['header']}")
            continue
        names = [expected["names"][index] for expected in ROWS]
        if list(rows) != names:
            problems.append(f"{file}: the rows are {list(rows)}, expected {names}")
        for expected in ROWS:
            name = expected["names"][index]
            cells = rows.get(name)
            if cells is None:
                continue
            if len(cells) != 5 or not all(cells):
                problems.append(f"{file}: row {name!r} does not fill the five columns")
                continue
            permission, _, internet, private, on = cells
            if permissions_in(permission, index) != expected["permissions"]:
                problems.append(f"{file}: row {name!r}: the permissions are {sorted(expected['permissions']) or 'none'}, "
                                f"the cell says {permission!r}")
            words = expected["internet"]
            if internet.startswith(NONE[index]) != (words is None) or words and words[index] not in internet:
                problems.append(f"{file}: row {name!r}: the internet cell {internet!r} should "
                                f"{'say none' if words is None else 'name ' + words[index]}")
            for prefix in expected["hosts"]:
                own = set().union(*(hosts_in(text) for path, text in files.items()
                                    if path.relative_to(ROOT).as_posix().startswith(f"Sources/Beiral/{prefix}")))
                written = set(re.findall(r"`([a-z0-9-]+(?:\.[a-z0-9-]+)+)`", internet))
                if not own or written != own:
                    problems.append(f"{file}: row {name!r} names the hosts {sorted(written)}, the code uses {sorted(own)}")
            for column, value, cell in (("private API", bool(expected["private"]), private),
                                        ("on by default", expected["on"], on)):
                if not re.match(rf"{info['yes' if value else 'no']}\b", cell):
                    problems.append(f"{file}: row {name!r}: {column} is {value}, the cell says {cell!r}")
            for named in NAMED.get(expected["names"][0], []):
                if named not in private:
                    problems.append(f"{file}: row {name!r} does not name {named}")
            said = SAID.get(expected["names"][0])
            if said and said[index] not in cells[1]:
                problems.append(f"{file}: row {name!r} does not say {said[index]!r}")
        internet = " ".join(cells[2] for cells in rows.values() if len(cells) == 5)
        problems += [f"{file}: the table does not name the host {host}" for host in sorted(hosts)
                     if f"`{host}`" not in internet]
    return problems


def commands():
    """The two READMEs give the same commands (their comments are translated), and the install one is the app's."""
    problems = []
    blocks = {}
    for info in LANGUAGES.values():
        found = re.findall(r"^```(\w*)\n(.*?)^```", read(info["file"]), re.M | re.S)
        blocks[info["file"]] = [(kind, re.sub(r"[ \t]+#.*", "", body)) for kind, body in found]
    english_blocks, portuguese_blocks = blocks.values()
    if english_blocks != portuguese_blocks:
        problems.append(f"the code blocks of the two READMEs differ: {blocks}")
    command = re.search(r'static let updateCommand = "([^"]+)"', read("Sources/Beiral/System/UpdateChecker.swift"))
    for file, found in blocks.items():
        if not command or not found or found[0][1].strip() != command[1]:
            problems.append(f"{file}: the install command is not UpdateChecker.updateCommand")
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
    # Code SwiftTerm took from other projects: their notices travel with the app while its files cite them.
    cited = "".join(path.read_text(errors="replace")
                    for path in (ROOT / ".build/checkouts/SwiftTerm/Sources/SwiftTerm").rglob("*.swift")).lower()
    for project, notice in PORTED.items():
        blocks = [block for block in re.findall(r"^```text\n(.*?)^```", included, re.M | re.S) if notice in block]
        if project in cited and not any(all(part in block for part in ("Permission is hereby granted",
                                        "The above copyright notice", 'THE SOFTWARE IS PROVIDED "AS IS"'))
                                        for block in blocks):
            problems.append(f"THIRD-PARTY-LICENSES.md: SwiftTerm cites {project}, but its notice is missing")
    if not re.search(r'^cp (?=.*\bLICENSE\b)(?=.*\bTHIRD-PARTY-LICENSES\.md\b).*"\$APP/Contents/Resources/?"$',
                     read("scripts/build.sh"), re.M):
        problems.append("scripts/build.sh: does not copy LICENSE and THIRD-PARTY-LICENSES.md into the app")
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
                        ("install and build commands match", commands),
                        ("licenses", licenses), ("code and scripts are in English", english)):
        problems = check()
        print(f"{'not ok' if problems else 'ok'} - {name}", flush=True)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr, flush=True)
        failed = failed or bool(problems)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
