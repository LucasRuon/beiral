#!/usr/bin/env python3
"""Proofs of the site (checks C54 to C59): one "ok - ..." line each, exit 1 when any of them fails.

Run from anywhere with Python, Playwright (Chromium), PyYAML, Pillow and NumPy. axe-core is read from a local file,
never a CDN:

    npm install --prefix ~/.cache/beiral-site-tests axe-core@4
    python3 Tests/site-tests.py                      # AXE_JS=/path/to/axe.min.js points at another copy

C54 also needs Bun, the /reanimate scripts and, per movement (open, switch, drop), a recording of the real app under
.reanimate/beiral/<movement>/ref/ (not versioned):

    <the video>          anywhere outside a capture folder, for example ref/source.mov
    ref/frames/          bun frames.ts --in <the video> --out ref/frames --fps 60 [--start, --end, --crop, --width]
    ref/source.json      {"app": "Beiral", "version": "1.0.0", "commit": "<of the recorded build>",
                          "date": "YYYY-MM-DD", "sha256": "<of the video>"}

Record with sample data only, over a plain light background, cropped like the page's `#stage` (640 by 240, the notch
centred at the top, the open notch as wide as the crop).

C54 refuses a reference whose video is missing or is not the one in source.json, whose frames are not the ones
extracted from that video, which has a capture.json (what /reanimate writes when it captures a page) beside the frames
or the video, or whose frames are the same as the page's own capture. That ties the frames to one file and stops the
page from being compared with itself. It does NOT prove the video shows the app: a recording of another version, of a
mock-up or of a re-encoded and resized capture of the page, with a manifest written to match, passes. Whoever records
is answering for what source.json says.

The motion is compared twice, after both sets of frames are cut to start at their own movement (a recording has no
trigger time). /reanimate compare.ts: start, end and duration within 80 ms. Then, read from the pixels
of both: which edges of the notch move (open) or which way the change travels (switch, drop), the average moment of
each stage (the shape and the content; the header and the body), their order and spacing, and the kind of easing (the
normalised curve, and whether it goes past the end). Stages closer than 20 ms in the recording have no order, a spacing
may differ by 35 ms, and easing is told apart only by kind: two springs with close parameters look the same. Both
comparisons read pixels: a recording whose colours have much more or less contrast than the page can fail on timing
with the same motion, and then the crop or the recording has to be looked at, not the limits.

C57 compares the title, the description and every heading, paragraph, list item and table cell of the page (not the
labels of the demonstration's buttons) with Tests/site-claims.json, where each claim is written in both languages beside
the README paragraph, bullet or table row that supports it. A change on either side fails until someone reads the claim
against the README again and updates that file by hand. Entries without "readme" are headings and labels.

What the proofs expect from the page, besides what a visitor reads: the notch is `#notch` with `data-state` open or
closed, inside `#stage`; the closed notch has a button to open it (`data-opens-notch`); the areas are tabs (`#tab-home`,
`#tab-shelf`, `#tab-capture`...); the Shelf files are the list items of `#shelf`; the loose demo file is `#demo-file`
and the "Drop a file" button `#drop-button`; in `#panel-widgets` each widget has a button named after it, with
`aria-pressed`, and a `[data-widget]` view; names that are the same in both languages carry `translate="no"`.

The names of the areas and of the widgets are read from the app's sources and from its Portuguese strings.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from contextlib import contextmanager
from datetime import datetime, timedelta
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

import numpy as np
from PIL import Image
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
# What the player's button is called while the music plays and while it is paused (the app's own strings).
PLAYER = {"en": ("Pause", "Play"), "pt": ("Pausar", "Tocar")}
# How long the notch waits to close after the pointer leaves, in ms, as the app sets it.
CLOSE_DELAY = round(1000 * float(re.search(r"defaultCloseDelay = ([\d.]+)",
                                           (ROOT / "Sources/Beiral/Settings/Preferences.swift").read_text())[1]))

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
    def page(self, lang="en", width=1440, height=900, clock=False, **options):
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
        if clock:
            page.clock.install()  # the page's timers only run ahead when the proof says so
        page.errors, page.requests = [], []
        page.on("pageerror", lambda error: page.errors.append(str(error)))
        page.on("request", lambda request: page.requests.append(request.url))
        page.on("websocket", lambda socket: page.requests.append(socket.url))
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

def check_player(page, lang):
    """The play button is named after what a press does, has no pressed state, and keeps both through a switch."""
    tab(page, lang, 0).click()
    settle(page)
    panel = page.locator("#panel-home")
    other = "pt" if lang == "en" else "en"
    button = panel.locator("button.play")
    for playing, then in ((0, 1), (1, 0)):
        if state(page) == "closed":  # a click on the language switch is a click outside the notch
            page.get_by_role("button", name=OPEN[lang], exact=True).click()
            settle(page)
        named = panel.get_by_role("button", name=PLAYER[lang][playing], exact=True)
        assert named.count() == 1, f"{lang}: no button named {PLAYER[lang][playing]!r}"
        assert button.get_attribute("aria-pressed") is None, "a name that changes and a pressed state contradict"
        named.click()
        assert button.get_attribute("aria-label") == PLAYER[lang][then]
        for code, shown in ((other, other), (lang, lang)):
            page.get_by_role("button", name=code.upper(), exact=True).dispatch_event("click")
            assert button.get_attribute("aria-label") == PLAYER[shown][then], (code, button.get_attribute("aria-label"))
    page.get_by_role("button", name=OPEN[lang], exact=True).click()
    settle(page)


def drop_file(page, lang, activate):
    """From another area, "Drop a file" shows the Shelf and leaves one more file there."""
    before = files_in_shelf(page)
    activate(tab(page, lang, 2))
    settle(page)
    assert shown_area(page) == AREAS[lang][2]
    activate(page.get_by_role("button", name=DROP[lang], exact=True))
    settle(page)
    assert files_in_shelf(page) == before + 1, (before, files_in_shelf(page))
    assert shown_area(page) == AREAS[lang][1] and state(page) == "open"


def files_in_shelf(page):
    return page.locator("#shelf li").count()


def close_delay(site):
    """Once the pointer leaves, the notch is still open just before the app's delay and closed just after it."""
    with site.page(clock=True) as page:
        settle(page)
        # From here on the page's timers run only as far as the proof says.
        page.clock.pause_at(datetime.now() + timedelta(seconds=1))
        page.mouse.move(*center(page.locator("#notch")), steps=4)
        page.mouse.move(8, 880)
        page.clock.run_for(CLOSE_DELAY - 30)
        assert state(page) == "open", f"closed before {CLOSE_DELAY - 30} ms"
        page.clock.run_for(60)
        assert state(page) == "closed", f"still open after {CLOSE_DELAY + 30} ms"


def drag_edges(site):
    """One drag at a time; a cancelled pointer or a lost capture leaves no copy and no file behind."""
    with site.page(width=390, height=844, has_touch=True, is_mobile=True) as page:
        settle(page)
        demo = page.locator("#demo-file")
        demo.scroll_into_view_if_needed()
        x, y = center(demo)
        notch = center(page.locator("#notch"))
        cdp = page.context.new_cdp_session(page)

        def send(kind, *fingers):
            cdp.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [
                {"id": number, "x": point[0], "y": point[1]} for number, point in fingers]})
            page.wait_for_timeout(50)

        ghosts = page.locator(".ghost")
        first, second = (1, (x - 20, y)), (2, (x + 20, y))
        count = files_in_shelf(page)
        send("touchStart", first)
        send("touchStart", first, second)
        assert ghosts.count() == 1, f"{ghosts.count()} copies with two fingers"
        send("touchMove", (1, notch), (2, (x + 20, y + 60)))
        send("touchEnd")
        settle(page)
        assert ghosts.count() == 0, "a copy was left on the page"
        assert files_in_shelf(page) == count + 1, files(page)

        send("touchStart", first)
        send("touchMove", (1, notch))
        assert ghosts.count() == 1
        send("touchCancel")
        settle(page)
        assert ghosts.count() == 0, "a cancelled pointer left its copy"
        assert files_in_shelf(page) == count + 1, files(page)

    with site.page() as page:
        settle(page)
        page.evaluate("""() => document.querySelector("#demo-file")
            .addEventListener("pointerdown", event => { window.dragger = event.pointerId; })""")
        count = files_in_shelf(page)
        notch = center(page.locator("#notch"))
        page.mouse.move(*center(page.locator("#demo-file")))
        page.mouse.down()
        page.mouse.move(*notch, steps=8)
        assert page.locator(".ghost").count() == 1
        page.evaluate("document.querySelector('#demo-file').releasePointerCapture(window.dragger)")
        page.mouse.move(notch[0] + 3, notch[1])
        settle(page)
        assert page.locator(".ghost").count() == 0, "a lost capture left the copy"
        page.mouse.up()
        settle(page)
        assert files_in_shelf(page) == count, files(page)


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
            drop_file(page, lang, lambda target: target.click())
            check_player(page, lang)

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
            drop_file(page, lang, lambda target: target.tap())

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
            for key, index in (("End", 3), ("Home", 0), ("End", 3)):
                page.keyboard.press(key)
                settle(page)
                assert shown_area(page) == names[index], f"{key} leaves {shown_area(page)} selected"
                assert page.evaluate(focused), f"{key} must keep the focus on the selected tab"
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
    close_delay(site)
    drag_edges(site)
    touch(site)
    keyboard(site)
    visitor_files(site)


# C56: criterion 50 -------------------------------------------------------------------------------------------------

SAMPLE = """async ({selector, ms}) => {
    const notch = document.querySelector("#notch");
    const seen = new Map();
    let scaled = false;
    // Asked again at every frame, so what the movement itself creates is followed from its first frame.
    const read = () => [notch, ...notch.querySelectorAll("*"), ...document.querySelectorAll("#demo-file")].forEach(element => {
        const box = element.getBoundingClientRect();
        const style = getComputedStyle(element);
        if (!box.width || style.visibility === "hidden") return;
        if (!seen.has(element)) seen.set(element, new Set());
        seen.get(element).add([box.x, box.y, box.width, box.height].map(Math.round).join(","));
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
    return {steps: Math.max(...[...seen.values()].map(set => set.size)), scaled};
}"""


def movements(page):
    """Open, change area, drop a file and close, sampling every frame; returns what moved and where it ended."""
    settle(page)
    close_notch(page)
    measured, states = {}, []
    for name, selector in (("open", "[data-opens-notch]"), ("switch", "#tab-capture"), ("drop", "#drop-button"),
                           ("close", "h1")):
        measured[name] = page.evaluate(SAMPLE, {"selector": selector, "ms": 900})
        settle(page)
        states.append((state(page), shown_area(page) if state(page) == "open" else None, files(page),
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


# Every block of text a visitor reads outside the demonstration's own buttons, in the order of the page.
BLOCKS = """() => {
    const clean = text => text.replace(/\\s+/g, " ").trim();
    const nodes = [...document.querySelectorAll(
        "h1, header p, main :is(h2, h3, p, li, dt, dd, th, td), main .command > *, footer p")];
    const nested = nodes.filter(node => nodes.some(other => other !== node && other.contains(node)));
    const squeeze = text => text.replace(/\\s+/g, "");
    const main = document.querySelector("main");
    return {
        blocks: [document.title, document.querySelector('meta[name="description"]').content,
                 ...nodes.map(node => clean(node.textContent))],
        stray: squeeze(main.textContent) !== squeeze(nodes.filter(n => main.contains(n)).map(n => n.textContent).join("")),
        nested: nested.map(node => clean(node.textContent))
    };
}"""


def readme_blocks(lang):
    """The paragraphs, bullets, table rows and headings of a README, each on one line."""
    blocks, current = set(), []

    def end():
        if current:
            blocks.add(" ".join(current))
        current.clear()

    for line in (ROOT / README[lang][0]).read_text().splitlines():
        if not line.strip() or line.startswith(("- ", "|", "#", "```", "![")):
            end()
        if line.strip():
            current.extend(line.split())
        if line.startswith(("|", "#")):
            end()
    end()
    return blocks


def check_claims(page, lang):
    review = "read it against the README again, then update Tests/site-claims.json"
    claims = json.loads((ROOT / "Tests" / "site-claims.json").read_text())
    found = page.evaluate(BLOCKS)
    assert not found["nested"], found["nested"]
    assert not found["stray"], f"{lang}: text in <main> outside the blocks that are reviewed"
    wanted = [claim[lang] for claim in claims]
    new = [text for text in found["blocks"] if text not in wanted]
    gone = [text for text in wanted if text not in found["blocks"]]
    assert not new and not gone, f"{lang}: the page changed; {review}. New: {new[:3]} Gone: {gone[:3]}"
    assert found["blocks"] == wanted, f"{lang}: the texts of the page changed places or repeat; {review}"
    readme = readme_blocks(lang)
    for claim in claims:
        if "readme" in claim:
            assert claim["readme"][lang], (claim[lang], "a claim without a source")
            for source in claim["readme"][lang]:
                assert source in readme, (f"{lang}: the README no longer says what supports {claim[lang]!r}; {review}. "
                                          f"It was: {source!r}")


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
            check_claims(page, lang)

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

    # The link to the top of the page keeps the language in use.
    blocked = "Object.defineProperty(window, 'localStorage', {get() { throw new Error('blocked'); }})"
    for query, saved, press, storage in (("?lang=pt", None, None, True), ("?lang=en", "pt", None, True),
                                         ("?lang=pt", None, "EN", True), ("?lang=en", None, "PT", False),
                                         ("?lang=pt", None, None, False), ("", None, "PT", False)):
        with site.page(None) as page:
            languages(page, ["en-US"])
            if not storage:
                page.context.add_init_script(blocked)
            if saved:
                page.goto(site.url)
                page.get_by_role("button", name=saved.upper(), exact=True).click()
            page.goto(site.url + query)
            if press:
                page.get_by_role("button", name=press, exact=True).click()
            wanted = html_lang(page)
            with page.expect_navigation():
                page.locator("a.brand").click()
            assert html_lang(page) == wanted, (query, saved, press, storage, html_lang(page), wanted)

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


# The sections and questions a visitor reads, without the controls that only work with JavaScript.
VISIBLE = """() => {
    const nodes = [...document.querySelectorAll("h1, header p, main :is(h2, h3, p, li, dt, dd, th, td), footer p, a[href]")]
        .filter(node => !node.closest(".js-only, #stage"));
    return {all: nodes.length, shown: nodes
        .filter(node => node.checkVisibility({visibilityProperty: true, opacityProperty: true})
                        && node.getBoundingClientRect().height > 0)
        .map(node => node.tagName + " " + node.innerText.replace(/\\s+/g, " ").trim())};
}"""


def no_script_shows_everything(site):
    for width in (375, 1440):
        with site.page("en", width=width) as page:
            settle(page)
            expected = page.evaluate(VISIBLE)
        with site.page("en", width=width, java_script_enabled=False) as page:
            found = page.evaluate(VISIBLE)
        missing = [text for text in expected["shown"] if text not in found["shown"]]
        assert found["shown"] == expected["shown"], (width, "without JavaScript, missing", missing[:5])
        # A wide window shows the table's header too: nothing at all may be hidden.
        assert width < 860 or len(found["shown"]) == found["all"], (width, found["all"] - len(found["shown"]), "hidden")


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


def use_everything(page, lang):
    """Every control of the page that stays on the page."""
    for index in (0, 3, 2, 1):
        tab(page, lang, index).click()
        settle(page)
    tab(page, lang, 3).click()
    for button in widget_buttons(page).all():
        button.click()
        settle(page)
    tab(page, lang, 0).click()
    page.locator("#panel-home button.play").click()
    page.locator("#panel-home input[type=checkbox]").first.click()
    tab(page, lang, 1).click()
    page.get_by_role("button", name=DROP[lang], exact=True).click()
    settle(page)
    page.locator("#notch .clear").click()
    page.mouse.move(*center(page.locator("#demo-file")))
    page.mouse.down()
    page.mouse.move(*center(page.locator("#notch")), steps=6)
    page.mouse.up()
    settle(page)
    close_notch(page)
    page.locator("#notch .opener").click()
    settle(page)
    page.get_by_role("button", name=COPY[lang], exact=True).click()
    for code in ("PT", "EN"):
        page.get_by_role("button", name=code, exact=True).click()


def no_requests_outside(site):
    for lang in LANG:
        with site.page(lang, clock=True) as page:
            settle(page)
            page.evaluate("window.scrollTo(0, document.body.scrollHeight)")
            page.evaluate("document.fonts.ready")
            settle(page)
            assert not external(site, page), external(site, page)
            fonts = [url for url in page.requests if url.endswith(".woff2")]
            assert any("bricolage" in url for url in fonts) and any("figtree" in url for url in fonts), fonts

            page.evaluate("window.scrollTo(0, 0)")
            use_everything(page, lang)
            # A minute of the page's own timers, then time for whatever they started to leave.
            page.clock.run_for(60_000)
            page.wait_for_timeout(500)
            assert not external(site, page), ("after using the page", external(site, page))

            # An early connection or a later load is declared in the markup even when nothing is requested yet.
            declared = page.evaluate("""() => [...document.querySelectorAll(
                "link[href], script[src], img[src], img[srcset], source, iframe, object, embed, video, audio")]
                .map(e => e.href || e.src || e.srcset || e.data || e.tagName)""")
            origin = site.url.split("/beiral/")[0] + "/"
            assert declared and all(address.startswith((origin, "data:")) for address in declared), declared
            assert page.locator('meta[http-equiv="refresh" i]').count() == 0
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


# Where the text of each element is, what colour it has and how large it is.
TEXTS = """selectors => selectors.map(selector => {
    const element = document.querySelector(selector);
    const style = getComputedStyle(element);
    let opacity = 1;
    for (let node = element; node; node = node.parentElement) opacity *= +getComputedStyle(node).opacity;
    const texts = [];
    const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) if (walker.currentNode.textContent.trim()) texts.push(walker.currentNode);
    const rects = texts.flatMap(text => {
        const range = document.createRange();
        range.selectNodeContents(text);
        return [...range.getClientRects()].filter(box => box.width > 1)
            .map(box => [box.x + scrollX, box.y + scrollY, box.width, box.height]);
    });
    const shown = element.checkVisibility({visibilityProperty: true, opacityProperty: true});
    return {selector, rects, opacity: shown ? opacity : 0, color: style.color.match(/[\\d.]+/g).map(Number),
            size: parseFloat(style.fontSize), weight: +style.fontWeight};
})"""
# Takes the letters and line icons away and leaves what is behind them.
UNPAINTED = """*, *::before, *::after { color: transparent !important; -webkit-text-fill-color: transparent !important;
    text-shadow: none !important; text-decoration-color: transparent !important; transition: none !important; }"""


def luminance(colors):
    """WCAG relative luminance of an array of sRGB colours."""
    part = np.asarray(colors, dtype=float) / 255
    linear = np.where(part <= 0.03928, part / 12.92, ((part + 0.055) / 1.055) ** 2.4)
    return linear @ np.array([0.2126, 0.7152, 0.0722])


def low_contrast(page, selectors):
    """Of these elements, those whose text is below 4.5:1, or 3:1 when large, against the pixels really behind it."""
    texts = page.evaluate(TEXTS, selectors)
    if not texts:
        return []
    position = page.evaluate("scrollY")
    style = page.add_style_tag(content=UNPAINTED)
    behind = np.asarray(Image.open(BytesIO(page.screenshot(full_page=True))).convert("RGB"), dtype=float)
    style.evaluate("style => style.remove()")
    page.evaluate("y => window.scrollTo({top: y, behavior: 'instant'})", position)
    bad = []
    for text in texts:
        if not text["opacity"]:
            continue
        worst = None
        alpha = text["opacity"] * (text["color"][3] if len(text["color"]) > 3 else 1)
        for x, y, width, height in text["rects"]:
            area = behind[max(int(y + height * 0.2), 0):int(y + height * 0.8) + 1:2,
                          max(int(x), 0):int(x + width) + 1:2]
            if not area.size:
                continue
            ink = area + (np.array(text["color"][:3]) - area) * alpha
            a, b = luminance(ink), luminance(area)
            ratio = float(((np.maximum(a, b) + 0.05) / (np.minimum(a, b) + 0.05)).min())
            worst = ratio if worst is None else min(worst, ratio)
        large = text["size"] >= 24 or (text["size"] >= 18.66 and text["weight"] >= 700)
        if worst is None:
            bad.append(f"{text['selector']}: its text could not be measured")
        elif worst < (3 if large else 4.5):
            bad.append(f"{text['selector']}: {worst:.2f}:1")
    return bad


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
                    result = page.evaluate("""async () => {
                        const report = await axe.run(document);
                        return {serious: report.violations
                                    .filter(v => v.impact === "serious" || v.impact === "critical")
                                    .map(v => v.id + ": " + v.nodes.map(n => n.target.join(" ")).join(", ")),
                                unsure: report.incomplete.filter(v => v.id === "color-contrast")
                                    .flatMap(v => v.nodes.map(n => n.target.join(" ")))};
                    }""")
                    assert not result["serious"], (lang, width, label, result["serious"])
                    # What axe cannot decide is measured on the pixels.
                    faint = low_contrast(page, result["unsure"])
                    assert not faint, (lang, width, label, faint[:8])


def pages_workflow():
    workflow = yaml.load((ROOT / ".github" / "workflows" / "pages.yml").read_text(), Loader=yaml.BaseLoader)
    # An allow list: anything else in the workflow fails until it is reviewed and added here.
    assert set(workflow) == {"name", "on", "permissions", "concurrency", "jobs"}, sorted(workflow)
    assert workflow["on"] == {"push": {"branches": ["main"], "paths": ["site/**", ".github/workflows/pages.yml"]},
                              "workflow_dispatch": ""}, workflow["on"]
    assert workflow["permissions"] == {"contents": "read", "pages": "write", "id-token": "write"}
    assert list(workflow["jobs"]) == ["deploy"]
    job = workflow["jobs"]["deploy"]
    assert set(job) == {"if", "runs-on", "timeout-minutes", "environment", "steps"}, sorted(job)
    assert job["if"] == "github.ref == 'refs/heads/main'"
    assert job["runs-on"] == "ubuntu-latest"
    assert job["environment"] == {"name": "github-pages", "url": "${{ steps.pages.outputs.page_url }}"}
    steps = [{key: value for key, value in step.items() if key != "name"} for step in job["steps"]]
    assert steps == [{"uses": "actions/checkout@v4"},
                     {"uses": "actions/upload-pages-artifact@v3", "with": {"path": "site"}},
                     {"id": "pages", "uses": "actions/deploy-pages@v4"}], steps


def check_robustness(site):
    no_script(site)
    no_script_shows_everything(site)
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


def bun_script(bun, script, *arguments):
    subprocess.run([bun, str(REANIMATE / script), *arguments], check=True, capture_output=True, text=True)


def load_frames(folder):
    return [np.asarray(Image.open(path).convert("RGB").resize((640, 240)), dtype=np.float32)
            for path in sorted(folder.glob("*.png"))]


def recorded_reference(name, bun):
    """The frames of one movement, refused unless they come from the recording that the manifest beside them names."""
    folder = REFERENCE / name / "ref"
    frames = folder / "frames"
    about = json.loads((frames / "frames.json").read_text())
    video = Path(about.get("input", ""))
    assert video.is_absolute() and video.is_file(), f"{name}: frames.json names no existing video: {str(video)!r}"
    for place in (folder, frames, video.parent):
        assert not (place / "capture.json").exists(), \
            f"{name}: {place} holds a capture of a page (capture.json), not a recording of the app"
    manifest = folder / "source.json"
    assert manifest.is_file(), f"{name}: {manifest} is missing (see the top of this file)"
    source = json.loads(manifest.read_text())
    assert source.get("app") == "Beiral", f"{name}: source.json is not about the app"
    for key, pattern in (("version", r"\d+\.\d+(\.\d+)?"), ("commit", r"[0-9a-f]{7,40}"),
                         ("date", r"\d{4}-\d{2}-\d{2}"), ("sha256", r"[0-9a-f]{64}")):
        assert re.fullmatch(pattern, str(source.get(key, ""))), f"{name}: source.json: {key} is {source.get(key)!r}"
    known = subprocess.run(["git", "-C", str(ROOT), "cat-file", "-e", source["commit"] + "^{commit}"],
                           capture_output=True)
    assert known.returncode == 0, f"{name}: source.json: no commit {source['commit']} in this repository"
    assert hashlib.sha256(video.read_bytes()).hexdigest() == source["sha256"], \
        f"{name}: {video} is not the video of source.json"

    # The frames must be the ones of that video: extract them again, the same way, and compare.
    with TemporaryDirectory() as again:
        arguments = ["--in", str(video), "--out", again, "--fps", str(about["fps"]), "--start", str(about["start"])]
        if about.get("end") is not None:
            arguments += ["--end", str(about["end"])]
        if about.get("crop"):
            arguments += ["--crop", ",".join(str(about["crop"][key]) for key in ("x", "y", "width", "height"))]
        if about.get("outWidth"):
            arguments += ["--width", str(about["outWidth"])]
        bun_script(bun, "frames.ts", *arguments)
        kept, extracted = sorted(frames.glob("*.png")), sorted(Path(again).glob("*.png"))
        assert [p.name for p in kept] == [p.name for p in extracted] and all(
            np.array_equal(np.asarray(Image.open(a)), np.asarray(Image.open(b))) for a, b in zip(kept, extracted)), \
            f"{name}: the frames are not the ones of the video"
    return frames, about


def same_picture(a, b):
    """Two frames that differ by no more than a video codec does."""
    return (np.abs(a - b).max(axis=2) > 32).mean() < 0.002


# Stages of a movement, read from the pixels: the same reading for the recording and for the clone.

def notch_box(frame):
    """(left, top, right, bottom) of the largest near-black region: the notch."""
    dark = (frame.max(axis=2) < 48)[::4, ::4]
    seen = np.zeros_like(dark)
    best, box = 0, (0, 0, 0, 0)
    for start in zip(*np.nonzero(dark)):
        if seen[start]:
            continue
        seen[start] = True
        cells, stack = [], [start]
        while stack:
            y, x = stack.pop()
            cells.append((y, x))
            for cell in ((y + 1, x), (y - 1, x), (y, x + 1), (y, x - 1)):
                if 0 <= cell[0] < dark.shape[0] and 0 <= cell[1] < dark.shape[1] and dark[cell] and not seen[cell]:
                    seen[cell] = True
                    stack.append(cell)
        if len(cells) > best:
            ys, xs = zip(*cells)
            best, box = len(cells), tuple(int(v) for v in (min(xs) * 4, min(ys) * 4, max(xs) * 4 + 4, max(ys) * 4 + 4))
    return box


def crossing(curve, level):
    """The first frame at which the curve reaches the level, between frames."""
    for i, value in enumerate(curve):
        if value >= level:
            return float(i) if i == 0 else i - 1 + (level - curve[i - 1]) / (value - curve[i - 1])
    raise AssertionError(f"a stage of the movement never reaches {level:.0%}")


def onset(frames):
    """The last frame before the movement: the change from the first frame is still under 2% of its largest."""
    changed = [int((np.abs(frame - frames[0]).max(axis=2) > 24).sum()) for frame in frames]
    assert max(changed) > 200, "nothing moves in these frames"
    return next(i for i, count in enumerate(changed) if count > 0.02 * max(changed)) - 1


def aligned(folder, sources):
    """Copies of two sets of frames that both start four frames before the movement and have the same length."""
    starts = {name: onset(load_frames(source)) for name, source in sources.items()}
    lead = min(4, *starts.values())
    files = {name: sorted(source.glob("*.png"))[starts[name] - lead:] for name, source in sources.items()}
    size = min(len(found) for found in files.values())
    for name, found in files.items():
        shutil.rmtree(folder / name, ignore_errors=True)
        (folder / name).mkdir(parents=True)
        for number, path in enumerate(found[:size], 1):
            shutil.copy(path, folder / name / f"{number:04d}.png")
    return folder / "ref", folder / "clone"


def mean_time(curve, start):
    """The average moment, in frames after the start, at which a stage happens: the area above its curve."""
    return float(sum(1 - min(max(value, 0), 1) for value in curve[start:]))


def easing_shape(curve):
    """The curve from its start to 98%, on 21 points of its own duration, so that only its shape is left."""
    half = int(crossing(curve, 0.5))
    start = max((i for i, value in enumerate(curve[:half + 1]) if value <= 0.02), default=0)
    part = curve[start:]
    end = crossing(part, 0.98)
    return np.interp(np.linspace(0, end, 21), np.arange(len(part)), part)


def sign(value, threshold):
    return 0 if abs(value) < threshold else (1 if value > 0 else -1)


def projection(frames, rows):
    """How far each frame has gone from the first picture to the last one, in a band of rows."""
    first = frames[0][rows]
    change = frames[-1][rows] - first
    total = float((change * change).sum())
    assert total > 0, "nothing changes between the first and the last frame of the movement"
    return [float(((frame[rows] - first) * change).sum()) / total for frame in frames]


def read_movement(name, frames):
    """({stage: curve from 0 to 1}, direction, the stage whose easing is compared)."""
    if name == "open":
        boxes = [notch_box(frame) for frame in frames]
        first, last = boxes[0], boxes[-1]
        grown = (last[3] - last[1]) - (first[3] - first[1])
        assert grown > 40, "the notch does not open in these frames"

        def brightness(frame, box):
            # The open content below the closed notch's height, inside the shape as it is at that moment.
            part = frame[34:max(box[3] - 6, 34), box[0] + 12:max(box[2] - 12, 0)]
            return float(np.clip(part.mean(axis=2) - 14, 0, None).mean()) if part.size else 0.0

        full = brightness(frames[-1], last)
        assert full > 0, "no content shows in the open notch"
        stages = {"shape": [((box[3] - box[1]) - (first[3] - first[1])) / grown for box in boxes],
                  "content": [brightness(frame, box) / full for frame, box in zip(frames, boxes)]}
        direction = {edge: sign(last[i] - first[i], 8) for i, edge in enumerate(("left", "top", "right", "bottom"))}
        return stages, direction, "shape"
    stages = {"header": projection(frames, slice(0, 40)), "body": projection(frames, slice(40, 240))}
    # Pixels that are neither as at the start nor as at the end: where they are, over time, says which way it goes.
    centres = []
    for frame in frames:
        moving = (np.abs(frame - frames[0]).max(axis=2) > 24) & (np.abs(frame - frames[-1]).max(axis=2) > 24)
        if moving.sum() > 30:
            centres.append(float(np.nonzero(moving)[1].mean()) / 640)
    half = len(centres) // 2
    trend = float(np.mean(centres[half:]) - np.mean(centres[:half])) if half else 0.0
    return stages, {"across": sign(trend, 0.03)}, "body"


def compare_stages(name, reference, clone, fps):
    """What is different between the two movements, as sentences; nothing when they agree."""
    (stages, direction, main), (other, other_direction, _) = read_movement(name, reference), read_movement(name, clone)
    wrong = [f"direction of {key}: {other_direction[key]} instead of {value}"
             for key, value in direction.items() if value and other_direction[key] != value]

    def moments(curves, frames):
        start = onset(frames)
        return {stage: mean_time(curve, start) * 1000 / fps for stage, curve in curves.items()}

    wanted, found = moments(stages, reference), moments(other, clone)
    wrong += [f"{stage} happens at {found[stage]:.0f} ms instead of {wanted[stage]:.0f} ms"
              for stage in wanted if abs(found[stage] - wanted[stage]) > 80]
    names = list(wanted)
    for i, first in enumerate(names):
        for second in names[i + 1:]:
            lag, lag_found = wanted[second] - wanted[first], found[second] - found[first]
            if abs(lag) > 20 and lag * lag_found <= 0:
                wrong.append(f"order: {first} and {second} swap")
            elif abs(lag - lag_found) > 35:
                wrong.append(f"{second} follows {first} by {lag_found:.0f} ms instead of {lag:.0f} ms")
    curve, curve_found = stages[main], other[main]
    if (max(curve) > 1.012) != (max(curve_found) > 1.012):
        wrong.append(f"easing of the {main}: it goes past the end in one of the two only")
    distance = float(np.abs(easing_shape(curve) - easing_shape(curve_found)).max())
    if distance > 0.15:
        wrong.append(f"easing of the {main}: another kind of curve (they differ by {distance:.0%} of the way)")
    return wrong


def check_motion(site):
    missing = [name for name in CAPTURES if not list((REFERENCE / name / "ref" / "frames").glob("*.png"))]
    assert not missing, (
        "the reference recording of the real app does not exist yet. Record it with sample data only and prepare it as "
        "the top of this file says, in: "
        + ", ".join(str(REFERENCE.relative_to(ROOT) / name / "ref") for name in missing))
    bun = shutil.which("bun")
    assert bun, "Bun is needed to run the /reanimate scripts"
    assert (REANIMATE / "compare.ts").is_file(), f"/reanimate scripts not found at {REANIMATE}"
    problems = []
    for name, (prepare, trigger, target) in CAPTURES.items():
        folder = REFERENCE / name
        reference, about = recorded_reference(name, bun)
        duration = round(len(list(reference.glob("*.png"))) / about["fps"] * 1000)
        bun_script(bun, "capture.ts", "--url", site.url + "?lang=en", "--out", str(folder / "clone"), "--selector",
                   "#stage", "--trigger", trigger, "--target", target, "--pre-js", prepare, "--duration",
                   str(duration), "--fps", str(about["fps"]), "--clock", "virtual")
        # The reference went through a video codec, so the clone is read from its video too.
        shutil.rmtree(folder / "clone-video", ignore_errors=True)
        bun_script(bun, "frames.ts", "--in", str(folder / "clone" / "video.mp4"), "--out", str(folder / "clone-video"),
                   "--fps", str(about["fps"]))
        # Against both forms of the capture: a copy of the page may have been kept as pictures or as video.
        captured = load_frames(folder / "clone" / "frames") + load_frames(folder / "clone-video")
        recorded = load_frames(reference)
        twins = sum(any(same_picture(frame, other) for other in captured) for frame in recorded)
        assert twins < 0.9 * len(recorded), \
            f"{name}: {twins} of {len(recorded)} reference frames are the page's own: the page cannot be its reference"

        # Both start at their own movement: what compare.ts would otherwise measure is the codec's noise before it.
        ref, clone = aligned(folder / "aligned", {"ref": reference, "clone": folder / "clone-video"})
        bun_script(bun, "compare.ts", "--ref", str(ref), "--clone", str(clone), "--out", str(folder / "compare"),
                   "--fps", str(about["fps"]), "--offset", "0", "--motion-threshold", "0.08")
        report = json.loads((folder / "compare" / "report.json").read_text())
        if not report["pass"]["timing"]:
            problems.append(f"{name}: timing {report['motion']['timingError']}")
        problems += [f"{name}: {sentence}"
                     for sentence in compare_stages(name, load_frames(ref), load_frames(clone), about["fps"])]
    assert not problems, f"{problems} (see {REFERENCE})"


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
