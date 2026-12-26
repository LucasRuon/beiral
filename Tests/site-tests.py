#!/usr/bin/env python3
"""Proofs of the site (checks C54 to C59): one "ok - ..." line each, exit 1 when any of them fails.

Run from anywhere with Python, Playwright (Chromium) and PyYAML. axe-core is read from a local file, never a CDN:

    npm install --prefix ~/.cache/beiral-site-tests axe-core@4
    python3 Tests/site-tests.py                      # AXE_JS=/path/to/axe.min.js points at another copy

C54 also needs the recording of the real app (.reanimate/beiral/, not versioned), Bun and the /reanimate scripts.

What the proofs expect from the page, besides what a visitor reads: the notch is `#notch` with `data-state` open or
closed, inside `#stage`; the closed notch has a button to open it (`data-opens-notch`); the areas are tabs (`#tab-home`,
`#tab-shelf`, `#tab-capture`...); the Shelf files are the list items of `#shelf`; the loose demo file is `#demo-file`
and the "Drop a file" button `#drop-button`; in `#panel-widgets` each widget has a button named after it, with
`aria-pressed`, and a `[data-widget]` view; names that are the same in both languages carry `translate="no"`.

The names of the areas and of the widgets are read from the app's sources and from its Portuguese strings.
"""
import json
import os
import re
import shutil
import subprocess
import sys
from contextlib import contextmanager
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

from playwright.sync_api import sync_playwright
import yaml

ROOT = Path(__file__).resolve().parent.parent
REPO = "https://github.com/LucasRuon/beiral"
COMMAND = "curl -fsSL --retry 3 https://raw.githubusercontent.com/LucasRuon/beiral/main/scripts/install.sh | bash"
UNQUARANTINE = "xattr -dr com.apple.quarantine /Applications/Beiral.app"
AXE = Path(os.environ.get("AXE_JS", "~/.cache/beiral-site-tests/node_modules/axe-core/axe.min.js")).expanduser()
REANIMATE = Path(os.environ.get("REANIMATE_SCRIPTS", "~/.claude/skills/reanimate/scripts")).expanduser()
REFERENCE = ROOT / ".reanimate" / "beiral"
WIDTHS = (375, 768, 1440)

LANG = {"en": "en", "pt": "pt-BR"}


def app_names():
    """What the app calls its areas and widgets: the order and the English from the code, the Portuguese from pt.lproj."""
    portuguese = dict(re.findall(r'^"([^"\n]+)" = "([^"\n]*)";$',
                                 (ROOT / "Resources/pt.lproj/Localizable.strings").read_text(), re.M))

    def titles(file, enum):
        body = (ROOT / "Sources/Beiral" / file).read_text().split(f"enum {enum}:", 1)[1]
        cases = [case.strip() for case in re.search(r"^ +case (.+)$", body, re.M)[1].split(",")]
        source = body.split("var title: String", 1)[1].split("var symbol", 1)[0]
        found = {}
        for case, key, default in re.findall(
                r'case \.(\w+): String\(localized: "([^"]+)"(?:, defaultValue: "([^"]+)")?\)', source):
            found[case] = {"en": default or key, "pt": portuguese[key]}
        for case, literal in re.findall(r'case \.(\w+): "([^"]+)"', source):
            found[case] = {"en": literal, "pt": literal}
        return {case: found[case] for case in cases}

    return titles("Notch/NotchModel.swift", "Workspace"), titles("Widgets/WidgetsView.swift", "WidgetKind")


WORKSPACES, WIDGETS = app_names()
# The configuration the page shows, a real one: the "In the notch" menu with names and every other area turned off.
SHOWN = ("nook", "tray", "capture", "widgets")
assert set(SHOWN) <= set(WORKSPACES), "an area of the page is not an area of the app"
AREAS = {lang: [names[lang] for case, names in WORKSPACES.items() if case in SHOWN] for lang in ("en", "pt")}
OPEN = {"en": "Open the notch", "pt": "Abrir o notch"}
DROP = {"en": "Drop a file", "pt": "Soltar um arquivo"}
COPY = {"en": "Copy", "pt": "Copiar"}
DOWNLOAD = {"en": "Download for Mac", "pt": "Baixar para Mac"}

# What the page has to say in each language (criterion 51; first launch is criterion 31).
CONTENT = {
    "en": ["Beiral", "open source", "Demo", COMMAND, "not notarized", "System Settings › Privacy & Security",
           "Open Anyway", UNQUARANTINE, "permission is requested only when you use", "macOS 26", "Apple Silicon",
           "MIT", "Home", "Shelf", "Basket", "Clipboard panel", "Capture", "Messages", "AI agents", "Widgets",
           "Notices", "Lock screen", "yt-dlp", "Shortcuts", "private macOS API"],
    "pt": ["Beiral", "código aberto", "Demonstração", COMMAND, "não é notarizado",
           "Ajustes do Sistema › Privacidade e Segurança", "Abrir Mesmo Assim", UNQUARANTINE,
           "permissão só é solicitada quando você usa", "macOS 26", "Apple Silicon", "MIT", "Início", "Bandeja",
           "Cesta", "Prateleira", "Captura", "Mensagens", "Agentes de IA", "Widgets", "Avisos", "Tela de bloqueio",
           "yt-dlp", "Atalhos", "API privada do macOS"],
}
# Criterion 40 names these nine; the site's summary has to keep every one of them.
SENSITIVE = {
    "en": ["Music", "Lock screen", "Messages", "AI agents", "Video download (yt-dlp)", "Weather (Open-Meteo)",
           "Lyrics (LRCLIB)", "Link previews", "New version notice"],
    "pt": ["Música", "Tela de bloqueio", "Mensagens", "Agentes de IA", "Download de vídeo (yt-dlp)",
           "Clima (Open-Meteo)", "Letras (LRCLIB)", "Prévia de links", "Aviso de versão nova"],
}
README = {"en": ("README.md", "## Permissions, data and network", ("Yes", "No", "None")),
          "pt": ("README.pt-BR.md", "## Permissões, dados e rede", ("Sim", "Não", "Nenhum"))}
# Other notch apps (criterion 56). The first name is assembled: clean-check.sh rejects it written out.
OTHER_APPS = ["notch" + "nook", "notchdrop", "boring notch", "boring.notch", "dynamiclake", "topnotch", "mediamate",
              "notchmeister"]


class Site:
    def __init__(self, browser, url):
        self.browser, self.url = browser, url

    @contextmanager
    def page(self, lang="en", width=1440, height=900, **options):
        context = self.browser.new_context(viewport={"width": width, "height": height},
                                           **{"locale": "en-US", **options})
        # Never touch the real clipboard: keep what the page writes.
        context.add_init_script("""
            window.copied = [];
            Object.defineProperty(navigator, "clipboard", {configurable: true, value: {
                writeText: async text => { window.copied.push(text); },
                readText: async () => { throw new Error("the page must not read the clipboard"); },
                read: async () => { throw new Error("the page must not read the clipboard"); }
            }});
        """)
        # Generous limits: they only matter on a busy machine, and no proof depends on how long a load takes.
        context.set_default_timeout(90_000)
        page = context.new_page()
        page.errors, page.requests = [], []
        page.on("pageerror", lambda error: page.errors.append(str(error)))
        page.on("request", lambda request: page.requests.append(request.url))
        page.on("response", lambda response: response.status >= 400 and page.errors.append(
            f"{response.status} {response.url}"))
        try:
            response = page.goto(self.url + (f"?lang={lang}" if lang else ""))
            assert response.status == 200, response.status
            page.wait_for_load_state("networkidle")
            yield page
            assert not page.errors, page.errors
        finally:
            context.close()


def state(page):
    return page.locator("#notch").get_attribute("data-state")


def expect_state(page, wanted):
    page.wait_for_function("wanted => document.querySelector('#notch').dataset.state === wanted", arg=wanted,
                           timeout=20_000)


def settle(page):
    """Wait until nothing on the page is still animating."""
    page.wait_for_timeout(120)
    page.wait_for_function("document.getAnimations().every(a => a.playState !== 'running')", timeout=20_000)


def close_notch(page):
    page.keyboard.press("Escape")
    expect_state(page, "closed")
    settle(page)


def tab(page, lang, index):
    return page.get_by_role("tab", name=AREAS[lang][index], exact=True)


def shown_area(page):
    """The name of the selected tab, after checking that exactly one panel is on screen and it belongs to it."""
    selected = page.locator('#notch [role="tab"][aria-selected="true"]')
    assert selected.count() == 1, "one tab must be selected"
    panels = page.locator('#notch [role="tabpanel"]:visible')
    assert panels.count() == 1, f"{panels.count()} panels visible"
    assert panels.get_attribute("id") == selected.get_attribute("aria-controls")
    return " ".join(selected.inner_text().split())


def files(page):
    return [" ".join(text.split()) for text in page.locator("#shelf li:visible").all_inner_texts()]


def center(locator):
    box = locator.bounding_box()
    assert box, "element has no box"
    return box["x"] + box["width"] / 2, box["y"] + box["height"] / 2


def check_menu(page, lang):
    """The menu has the four areas of the app, in the app's order and by the app's names, and nothing else."""
    assert page.locator('#notch [role="tablist"]').count() == 1
    shown = [" ".join(text.split()) for text in page.locator('#notch [role="tab"]').all_inner_texts()]
    assert shown == AREAS[lang], f"areas on the page {shown}, areas of the app {AREAS[lang]}"
    for index in range(len(shown)):
        assert tab(page, lang, index).count() == 1, f"no tab named exactly {AREAS[lang][index]!r}"


def widget_buttons(page):
    return page.locator("#panel-widgets button[aria-pressed]")


def check_widgets(page, lang, activate):
    """The Widgets area holds widgets of the app, in the app's order, the Clipboard among them, none already in Home."""
    activate(tab(page, lang, 3))
    settle(page)
    names = [button.get_attribute("aria-label") for button in widget_buttons(page).all()]
    every = {names_of[lang]: case for case, names_of in WIDGETS.items()}
    assert len(names) >= 2 and WIDGETS["clipboard"][lang] in names, names
    assert names == [name for name in every if name in names], f"not the app's widgets in its order: {names}"
    assert not {every[name] for name in names} & {"pomodoro", "todos"}, f"already in Home: {names}"
    for name in [*names, WIDGETS["clipboard"][lang]]:
        button = page.locator("#panel-widgets").get_by_role("button", name=name, exact=True)
        activate(button)
        settle(page)
        assert button.get_attribute("aria-pressed") == "true", name
        views = page.locator("#panel-widgets [data-widget]:visible")
        assert views.count() == 1 and views.get_attribute("data-widget") == every[name], name
        assert state(page) == "open"


def check_areas(page, lang, activate):
    check_menu(page, lang)
    check_widgets(page, lang, activate)
    for index in (2, 3, 0, 1):
        activate(tab(page, lang, index))
        settle(page)
        assert shown_area(page) == AREAS[lang][index]
        assert state(page) == "open"


# C55: criterion 48 -------------------------------------------------------------------------------------------------

def pointer(site):
    for lang in LANG:
        with site.page(lang) as page:
            settle(page)
            close_notch(page)
            x, y = center(page.locator("#notch"))
            page.mouse.move(x, y, steps=4)
            expect_state(page, "open")
            settle(page)
            check_areas(page, lang, lambda target: target.click())

            before = files(page)
            page.get_by_role("button", name=DROP[lang], exact=True).click()
            settle(page)
            assert len(files(page)) == len(before) + 1, (before, files(page))
            assert shown_area(page) == AREAS[lang][1] and state(page) == "open"

            # The pointer leaving closes it, as in the app.
            page.mouse.move(*center(page.locator("#notch")), steps=4)
            page.wait_for_timeout(400)
            assert state(page) == "open", "it must stay open under the pointer"
            page.mouse.move(8, 880, steps=4)
            expect_state(page, "closed")

        with site.page(lang) as page:
            # Dragging the demo file to the closed notch opens the Shelf and leaves the file there.
            settle(page)
            close_notch(page)
            demo = page.locator("#demo-file")
            name = " ".join(demo.locator("[data-file-name]").inner_text().split())
            assert name and not any(name in entry for entry in files(page))
            page.mouse.move(*center(demo))
            page.mouse.down()
            page.mouse.move(*center(page.locator("#notch")), steps=12)
            expect_state(page, "open")
            settle(page)
            page.mouse.move(*center(page.locator("#notch")), steps=4)
            page.mouse.up()
            settle(page)
            assert shown_area(page) == AREAS[lang][1]
            assert sum(name in entry for entry in files(page)) == 1, files(page)

            # Dropping it away from the notch keeps nothing.
            page.reload()
            settle(page)
            count = len(files(page))
            page.mouse.move(*center(page.locator("#demo-file")))
            page.mouse.down()
            page.mouse.move(20, 880, steps=8)
            page.mouse.up()
            settle(page)
            assert len(files(page)) == count


def touch(site):
    for lang in LANG:
        with site.page(lang, width=390, height=844, has_touch=True, is_mobile=True) as page:
            settle(page)
            page.touchscreen.tap(12, 830)
            expect_state(page, "closed")
            settle(page)
            page.get_by_role("button", name=OPEN[lang], exact=True).tap()
            expect_state(page, "open")
            settle(page)
            check_areas(page, lang, lambda target: target.tap())
            before = files(page)
            page.get_by_role("button", name=DROP[lang], exact=True).tap()
            settle(page)
            assert len(files(page)) == len(before) + 1, (before, files(page))

        with site.page(lang, width=390, height=844, has_touch=True, is_mobile=True) as page:
            settle(page)
            count = len(files(page))
            demo = page.locator("#demo-file")
            demo.scroll_into_view_if_needed()
            start, end = center(demo), center(page.locator("#notch"))
            cdp = page.context.new_cdp_session(page)

            def send(kind, x=None, y=None):
                points = [] if x is None else [{"x": x, "y": y}]
                cdp.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": points})

            send("touchStart", *start)
            for step in range(1, 13):
                send("touchMove", start[0] + (end[0] - start[0]) * step / 12,
                     start[1] + (end[1] - start[1]) * step / 12)
                page.wait_for_timeout(16)
            send("touchEnd")
            settle(page)
            assert len(files(page)) == count + 1, files(page)


def keyboard(site):
    def tab_to(page, locator):
        for _ in range(60):
            if locator.evaluate("e => e === document.activeElement"):
                return
            page.keyboard.press("Tab")
        raise AssertionError("not reachable with the Tab key")

    for lang in LANG:
        with site.page(lang) as page:
            settle(page)
            close_notch(page)
            opener = page.get_by_role("button", name=OPEN[lang], exact=True)
            tab_to(page, opener)
            page.keyboard.press("Enter")
            expect_state(page, "open")
            settle(page)
            # Focus lands on the selected tab; arrows move between areas.
            names = AREAS[lang]
            focused = "document.activeElement.getAttribute('role') === 'tab'"
            assert page.evaluate(focused), "opening with the keyboard must focus the selected tab"
            start = names.index(shown_area(page))
            for step in range(1, 5):
                page.keyboard.press("ArrowRight")
                settle(page)
                assert shown_area(page) == names[(start + step) % 4]
            page.keyboard.press("ArrowLeft")
            settle(page)
            assert shown_area(page) == names[(start - 1) % 4]
            check_menu(page, lang)

            def press(target):
                if target.get_attribute("role") == "tab":
                    target.focus()
                else:
                    tab_to(page, target)
                page.keyboard.press("Enter")

            check_widgets(page, lang, press)
            page.locator('#notch [role="tab"][aria-selected="true"]').focus()

            before = len(files(page)) if shown_area(page) == names[1] else None
            button = page.get_by_role("button", name=DROP[lang], exact=True)
            tab_to(page, button)
            page.keyboard.press("Enter")
            settle(page)
            assert shown_area(page) == names[1]
            assert len(files(page)) >= 1 and (before is None or len(files(page)) == before + 1)

            page.keyboard.press("Escape")
            expect_state(page, "closed")
            page.keyboard.press("Enter")
            expect_state(page, "open")


def visitor_files(site):
    """No file of the visitor is read: there is no file picker and a dropped file leaves no trace."""
    with site.page() as page:
        settle(page)
        assert page.locator('input[type="file"]').count() == 0
        before = files(page)
        result = page.evaluate("""() => {
            const data = new DataTransfer();
            data.items.add(new File(["secret"], "visitor-private.txt", {type: "text/plain"}));
            const notch = document.querySelector("#notch");
            const prevented = ["dragenter", "dragover", "drop"].map(type => !notch.dispatchEvent(
                new DragEvent(type, {bubbles: true, cancelable: true, dataTransfer: data})));
            return {over: prevented[1], drop: prevented[2]};
        }""")
        settle(page)
        assert result["over"] and result["drop"], "the browser would open the dropped file"
        assert files(page) == before
        assert "visitor-private" not in page.content()
        for script in sorted((ROOT / "site").rglob("*.js")):
            assert not re.search(r"FileReader|\.files\b|showOpenFilePicker|getAsFile|webkitGetAsEntry",
                                 script.read_text()), script.name


def check_interaction(site):
    pointer(site)
    touch(site)
    keyboard(site)
    visitor_files(site)


# C56: criterion 50 -------------------------------------------------------------------------------------------------

SAMPLE = """async ({selector, ms}) => {
    const stage = [document.querySelector("#notch"), ...document.querySelectorAll("#notch *, #demo-file")];
    const seen = stage.map(() => new Set());
    let scaled = false;
    const read = () => stage.forEach((element, index) => {
        const box = element.getBoundingClientRect();
        const style = getComputedStyle(element);
        if (!box.width || style.visibility === "hidden") return;
        seen[index].add([box.x, box.y, box.width, box.height].map(Math.round).join(","));
        // Lengths of the two axes of the matrix: a fixed tilt is not a scale.
        const matrix = style.transform.match(/^matrix\\(([^,]+),([^,]+),([^,]+),([^,]+)/);
        if (matrix && [Math.hypot(matrix[1], matrix[2]), Math.hypot(matrix[3], matrix[4])]
                .some(length => Math.abs(length - 1) > 0.001)) scaled = true;
    });
    read();
    document.querySelector(selector).click();
    const end = performance.now() + ms;
    await new Promise(done => {
        const frame = () => { read(); performance.now() < end ? requestAnimationFrame(frame) : done(); };
        requestAnimationFrame(frame);
    });
    return {steps: Math.max(...seen.map(set => set.size)), scaled};
}"""


def movements(page):
    """Open, change area and drop a file, sampling every frame; returns what moved and where it ended."""
    settle(page)
    close_notch(page)
    measured, states = {}, []
    for name, selector in (("open", "[data-opens-notch]"), ("switch", "#tab-capture"), ("drop", "#drop-button")):
        measured[name] = page.evaluate(SAMPLE, {"selector": selector, "ms": 900})
        settle(page)
        states.append((state(page), shown_area(page), files(page),
                       page.locator("#notch").bounding_box()))
    return measured, states


def check_reduced_motion(site):
    with site.page(reduced_motion="no-preference") as page:
        moving, expected = movements(page)
    # The sampler has to see the motion when there is motion, or the comparison below proves nothing.
    for name, result in moving.items():
        assert result["steps"] > 4, f"{name}: no motion without the preference ({result})"
    with site.page(reduced_motion="reduce") as page:
        still, reached = movements(page)
    for name, result in still.items():
        assert result["steps"] <= 2 and not result["scaled"], f"{name} still moves: {result}"
    assert reached == expected, (reached, expected)
    with site.page(reduced_motion="reduce") as page:
        settle(page)
        assert state(page) == "open"


# C57: criteria 51 and 56 -------------------------------------------------------------------------------------------

def readme_table(lang):
    file, heading, _ = README[lang]
    section = (ROOT / file).read_text().split(heading + "\n", 1)[1].split("\n## ", 1)[0]
    rows = [[cell.strip() for cell in line.strip().strip("|").split("|")]
            for line in section.splitlines() if line.startswith("|")]
    return {row[0]: {"internet": row[3], "private": row[4], "on": row[5]} for row in rows[2:]}


def check_table(page, lang):
    yes, no, none = README[lang][2]
    truth = readme_table(lang)
    table = page.locator("main table")
    assert table.count() == 1
    header = [" ".join(t.split()) for t in table.locator("thead th").all_text_contents()]
    columns = {
        "internet": next(i for i, text in enumerate(header) if "internet" in text.lower()),
        "private": next(i for i, text in enumerate(header) if "API" in text),
        "on": next(i for i, text in enumerate(header) if "default" in text or "ligado" in text),
    }
    rows = [[" ".join(t.split()) for t in row.locator("th, td").all_text_contents()]
            for row in table.locator("tbody tr").all()]
    names = [row[0] for row in rows]
    assert len(names) == len(set(names))
    for required in SENSITIVE[lang]:
        assert required in names, f"summary is missing {required}"
    for feature, expected in truth.items():
        if expected["private"].startswith(yes):
            assert feature in names, f"private API feature missing from the summary: {feature}"
    for row in rows:
        assert row[0] in truth, f"not a feature of the README: {row[0]}"
        expected = truth[row[0]]
        for key in ("private", "on"):
            word = yes if expected[key].startswith(yes) else no
            assert row[columns[key]].startswith(word), (row[0], key, row[columns[key]], expected[key])
        silent = expected["internet"].startswith(none)
        assert row[columns["internet"]].startswith(none) == silent, (row[0], row[columns["internet"]])


def check_content(site):
    for lang in LANG:
        with site.page(lang) as page:
            settle(page)
            assert page.locator("html").get_attribute("lang") == LANG[lang]
            text = " ".join(page.locator("body").inner_text().split())
            for term in CONTENT[lang]:
                assert term.lower() in text.lower(), f"{lang}: missing {term!r}"
            assert page.locator("h1").count() == 1
            headline = page.locator("h1").inner_text()
            assert lang == "pt" or not re.search(r"\beaves?\b", headline, re.I), headline
            assert page.locator("#notch").is_visible()
            downloads = page.get_by_role("link", name=DOWNLOAD[lang])
            assert downloads.count() >= 1
            for link in downloads.all():
                assert link.get_attribute("href") == REPO + "/releases/latest"
            hrefs = page.locator("a[href]").evaluate_all("links => links.map(a => a.getAttribute('href'))")
            assert REPO in hrefs and REPO + "/blob/main/LICENSE" in hrefs, hrefs
            icon = page.locator('link[rel="icon"]').get_attribute("href")
            assert page.request.get(site.url + icon).status == 200
            assert page.locator("#faq h3").count() >= 3
            check_table(page, lang)

            page.get_by_role("button", name=COPY[lang], exact=True).click()
            page.wait_for_function("window.copied.length === 1")
            assert page.evaluate("window.copied") == [COMMAND]

            everything = page.content().lower()
            for other in OTHER_APPS:
                assert other not in everything, other
    for path in sorted((ROOT / "site").rglob("*")):
        if path.suffix in (".html", ".js", ".css", ".txt", ".svg", ".json"):
            for other in OTHER_APPS:
                assert other not in path.read_text().lower(), (path.name, other)


# C58: criteria 52 and 53 -------------------------------------------------------------------------------------------

def languages(page, preferred):
    page.context.add_init_script(
        f"Object.defineProperty(Navigator.prototype, 'languages', {{get: () => {json.dumps(preferred)}}});"
        f"Object.defineProperty(Navigator.prototype, 'language', {{get: () => {json.dumps(preferred[0])}}});")


def html_lang(page):
    return page.locator("html").get_attribute("lang")


def strings(page):
    """Every text a visitor can meet, hidden areas included, outside names marked as not translatable."""
    return page.evaluate("""() => {
        const found = [document.title, document.querySelector('meta[name="description"]').content];
        for (const node of document.querySelectorAll("body, body *")) {
            if (node.closest('script, style, noscript, [translate="no"]')) continue;
            for (const name of ["alt", "title", "aria-label", "placeholder"])
                if (node.getAttribute(name)) found.push(node.getAttribute(name));
            for (const child of node.childNodes)
                if (child.nodeType === Node.TEXT_NODE && /\\p{L}{2,}/u.test(child.textContent))
                    found.push(child.textContent.trim());
        }
        return found;
    }""")


def check_language(site):
    def resolved(preferred, query, stored=None):
        with site.page(None) as page:
            languages(page, preferred)
            if stored:
                page.goto(site.url)
                page.get_by_role("button", name=stored.upper(), exact=True).click()
            page.goto(site.url + query)
            return html_lang(page)

    assert resolved(["en-US"], "?lang=pt", stored="en") == "pt-BR"
    assert resolved(["en-US"], "?lang=en", stored="pt") == "en"
    assert resolved(["en-US"], "?lang=de") == "en"
    assert resolved(["pt-BR"], "?lang=de") == "pt-BR"
    assert resolved(["en-US"], "?lang=de", stored="pt") == "pt-BR"
    assert resolved(["de", "pt-PT"], "") == "pt-BR"
    assert resolved(["en-GB", "pt-BR"], "") == "en"
    assert resolved(["fr-FR", "pt-BR"], "") == "pt-BR"
    assert resolved(["de", "fr"], "") == "en"
    assert resolved(["en-US"], "", stored="pt") == "pt-BR"
    assert resolved(["pt-BR"], "", stored="en") == "en"

    with site.page(None) as page:
        languages(page, ["en-US"])
        page.goto(site.url)
        settle(page)
        english, title = strings(page), page.title()
        page.evaluate("window.marker = 42")
        parts = page.locator('#notch [role="tablist"] *').count()
        for width in (1440, 375):
            page.set_viewport_size({"width": width, "height": 800})
            page.evaluate("window.scrollTo(0, 1500)")
            settle(page)
            position = page.evaluate("scrollY")
            assert position > 1000
            for code, lang in (("PT", "pt-BR"), ("EN", "en"), ("PT", "pt-BR"), ("EN", "en")):
                button = page.get_by_role("button", name=code, exact=True)
                button.dispatch_event("click")
                assert html_lang(page) == lang
                assert button.get_attribute("aria-pressed") == "true"
                assert page.evaluate("window.marker") == 42, "the page reloaded"
                assert page.locator('#notch [role="tablist"] *').count() == parts, "the switch broke the menu"
                assert page.evaluate("scrollY") == position, (width, code, page.evaluate("scrollY"), position)
                if lang == "en":
                    assert strings(page) == english and page.title() == title
                else:
                    portuguese = strings(page)
                    assert page.title() != title
                    assert len(portuguese) == len(english)
                    untouched = [a for a, b in zip(english, portuguese) if a == b]
                    assert not untouched, f"not translated: {untouched}"

    # Private windows may block storage: the switch still works for the visit.
    with site.page(None) as page:
        page.context.add_init_script(
            "Object.defineProperty(window, 'localStorage', {get() { throw new Error('blocked'); }})")
        page.goto(site.url)
        page.get_by_role("button", name="PT", exact=True).click()
        assert html_lang(page) == "pt-BR"


# C59: criteria 54 and 55 (and door 8) ------------------------------------------------------------------------------

def external(site, page):
    origin = site.url.split("/beiral/")[0] + "/"
    return [url for url in page.requests if not url.startswith((origin, "data:"))]


def no_script(site):
    with site.page("pt", java_script_enabled=False) as page:
        assert html_lang(page) == "en"
        text = " ".join(page.locator("body").inner_text().split()).lower()
        for term in CONTENT["en"]:
            assert term.lower() in text, f"without JavaScript: missing {term!r}"
        assert state(page) == "open"
        box = page.locator("#notch").bounding_box()
        assert box["width"] >= 500 and box["height"] >= 180, box
        assert page.locator("#shelf li:visible").count() >= 3
        for control in (COPY["en"], DROP["en"], OPEN["en"]):
            assert page.get_by_role("button", name=control, exact=True).count() == 0, control
        page.wait_for_timeout(600)
        assert page.locator("#notch").bounding_box() == box, "the notch must stand still"
        assert not external(site, page), external(site, page)


def no_requests_outside(site):
    for lang in LANG:
        with site.page(lang) as page:
            settle(page)
            page.evaluate("window.scrollTo(0, document.body.scrollHeight)")
            page.evaluate("document.fonts.ready")
            settle(page)
            assert not external(site, page), external(site, page)
            fonts = [url for url in page.requests if url.endswith(".woff2")]
            assert any("bricolage" in url for url in fonts) and any("figtree" in url for url in fonts), fonts
    for family in ("BricolageGrotesque", "Figtree"):
        assert "SIL Open Font License" in (ROOT / "site" / "fonts" / f"OFL-{family}.txt").read_text()


OVERFLOW = """() => {
    const bad = [];
    const width = document.documentElement.clientWidth;
    if (document.documentElement.scrollWidth > width) bad.push("page scrolls sideways");
    for (const root of [document.documentElement, document.body])
        if (getComputedStyle(root).overflowX !== "visible") bad.push("sideways overflow is hidden on " + root.tagName);
    for (const element of document.querySelectorAll("body *")) {
        if (element.closest('[aria-hidden="true"]')) continue;
        const box = element.getBoundingClientRect();
        const style = getComputedStyle(element);
        if (box.width < 2 || style.visibility === "hidden") continue;
        const name = element.tagName + "." + element.className + " " + element.textContent.trim().slice(0, 30);
        if (box.right > width + 0.5 || box.left < -0.5) bad.push("outside the window: " + name);
        else if (style.overflowX !== "visible" && element.scrollWidth > element.clientWidth + 1)
            bad.push("cut or scrolling: " + name);
    }
    return bad;
}"""


def no_overflow(site):
    for lang in LANG:
        for width in WIDTHS:
            with site.page(lang, width=width, height=800) as page:
                settle(page)
                for index in range(4):
                    tab(page, lang, index).click()
                    settle(page)
                    assert not page.evaluate(OVERFLOW), (lang, width, AREAS[lang][index], page.evaluate(OVERFLOW))
                tab(page, lang, 3).click()
                for button in widget_buttons(page).all():
                    button.click()
                    settle(page)
                    assert not page.evaluate(OVERFLOW), (lang, width, button.get_attribute("aria-label"),
                                                         page.evaluate(OVERFLOW))
                close_notch(page)
                assert not page.evaluate(OVERFLOW), (lang, width, "closed", page.evaluate(OVERFLOW))


def accessible(site):
    assert AXE.is_file(), f"axe-core not found at {AXE}: see the top of Tests/site-tests.py"
    for lang in LANG:
        for width in (375, 1440):
            with site.page(lang, width=width, height=900) as page:
                settle(page)
                page.add_script_tag(path=str(AXE))
                checks = [("closed", None, None)] + [(AREAS[lang][index], index, None) for index in range(4)]
                checks += [(WIDGETS[case][lang], 3, WIDGETS[case][lang]) for case in ("timers", "clipboard")]
                for label, index, widget in checks:
                    if index is None:
                        close_notch(page)
                    else:
                        if state(page) == "closed":
                            page.get_by_role("button", name=OPEN[lang], exact=True).click()
                        tab(page, lang, index).click()
                        if widget:
                            page.locator("#panel-widgets").get_by_role("button", name=widget, exact=True).click()
                    settle(page)
                    serious = page.evaluate("""async () => (await axe.run(document)).violations
                        .filter(v => v.impact === "serious" || v.impact === "critical")
                        .map(v => v.id + ": " + v.nodes.map(n => n.target.join(" ")).join(", "))""")
                    assert not serious, (lang, width, label, serious)


def pages_workflow():
    workflow = yaml.load((ROOT / ".github" / "workflows" / "pages.yml").read_text(), Loader=yaml.BaseLoader)
    assert workflow["on"]["push"]["branches"] == ["main"]
    assert "site/**" in workflow["on"]["push"]["paths"]
    assert workflow["permissions"]["pages"] == workflow["permissions"]["id-token"] == "write"
    job = workflow["jobs"]["deploy"]
    assert job["if"] == "github.ref == 'refs/heads/main'"
    upload = [s for s in job["steps"] if s.get("uses", "").startswith("actions/upload-pages-artifact@")]
    assert len(upload) == 1 and upload[0]["with"]["path"] == "site"
    assert any(s.get("uses", "").startswith("actions/deploy-pages@") for s in job["steps"])


def check_robustness(site):
    no_script(site)
    no_requests_outside(site)
    no_overflow(site)
    accessible(site)
    pages_workflow()


# C54: criteria 47 and 49 -------------------------------------------------------------------------------------------

# How each movement is played on the page when it is captured: what to prepare, the trigger and its target.
CAPTURES = {
    "open": ("document.dispatchEvent(new KeyboardEvent('keydown', {key: 'Escape', bubbles: true}))",
             "hover", "#notch"),
    "switch": ("document.querySelector('#tab-home').click()", "click", "#tab-shelf"),
    "drop": ("document.querySelector('#tab-shelf').click()", "click", "#drop-button"),
}


def check_motion(site):
    missing = [name for name in CAPTURES if not list((REFERENCE / name / "ref" / "frames").glob("*.png"))]
    assert not missing, (
        "the reference recording of the real app does not exist yet. Record it with sample data only and extract its "
        "frames with /reanimate (frames.ts --out <folder>) into: "
        + ", ".join(str(REFERENCE.relative_to(ROOT) / name / "ref" / "frames") for name in missing))
    bun = shutil.which("bun")
    assert bun, "Bun is needed to run the /reanimate scripts"
    assert (REANIMATE / "compare.ts").is_file(), f"/reanimate scripts not found at {REANIMATE}"
    for name, (prepare, trigger, target) in CAPTURES.items():
        folder = REFERENCE / name
        reference = folder / "ref" / "frames"
        frames = json.loads((reference / "frames.json").read_text())
        duration = round(len(list(reference.glob("*.png"))) / frames["fps"] * 1000)
        subprocess.run([bun, str(REANIMATE / "capture.ts"), "--url", site.url + "?lang=en", "--out",
                        str(folder / "clone"), "--selector", "#stage", "--trigger", trigger, "--target", target,
                        "--pre-js", prepare, "--duration", str(duration), "--fps", str(frames["fps"]), "--clock",
                        "virtual"], check=True, capture_output=True, text=True)
        subprocess.run([bun, str(REANIMATE / "compare.ts"), "--ref", str(reference), "--clone",
                        str(folder / "clone" / "frames"), "--out", str(folder / "compare"), "--motion-threshold",
                        "0.08"], check=True, capture_output=True, text=True)
        report = json.loads((folder / "compare" / "report.json").read_text())
        assert report["pass"]["timing"], f"{name}: {report['motion']['timingError']} (see {folder / 'compare'})"


PROOFS = [
    ("motion matches the recording within 80 ms", check_motion),
    ("notch responds to pointer, touch and keyboard", check_interaction),
    ("reduced motion", check_reduced_motion),
    ("content and copy button", check_content),
    ("language resolution and toggle", check_language),
    ("no script, no external requests, no overflow, accessible", check_robustness),
]


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def main():
    failed = 0
    with TemporaryDirectory() as folder, sync_playwright() as playwright:
        # Served under /beiral/, as on GitHub Pages, so only relative paths work.
        if (ROOT / "site").is_dir():
            shutil.copytree(ROOT / "site", Path(folder) / "beiral")
        with ThreadingHTTPServer(("127.0.0.1", 0), partial(QuietHandler, directory=folder)) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            browser = playwright.chromium.launch()
            site = Site(browser, f"http://127.0.0.1:{server.server_port}/beiral/")
            try:
                for name, proof in PROOFS:
                    try:
                        proof(site)
                        print(f"ok - {name}", flush=True)
                    except Exception as error:
                        failed += 1
                        print(f"not ok - {name}\n  {type(error).__name__}: {str(error)[:1500]}", flush=True)
                        if os.environ.get("SITE_TRACE"):
                            import traceback
                            traceback.print_exc()
            finally:
                browser.close()
                server.shutdown()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
