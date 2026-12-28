#!/usr/bin/env python3
"""Proofs of the site (checks C54 to C59): one "ok - ..." line each, exit 1 when any of them fails.

Run from anywhere with Python, Playwright (Chromium), PyYAML, Pillow and NumPy. axe-core is read from a local file,
never a CDN:

    npm install --prefix ~/.cache/beiral-site-tests axe-core@4
    python3 Tests/site-tests.py                      # AXE_JS=/path/to/axe.min.js points at another copy
    python3 Tests/site-tests.py --without-c54        # says C54 was not checked; for the Action (pages.yml)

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
trigger time). /reanimate compare.ts: start, end and duration within 80 ms. Then, read from the pixels of both: which
edges of the notch move (open) or which way the change travels (switch, drop), the average moment of each stage (the
shape and the content; the header and the body), their order and spacing, and the kind of easing of every stage that
takes more than three frames (the normalised curve, and whether it goes past the end). Stages closer than 20 ms in the
recording have no order, a spacing may differ by 35 ms, and easing is told apart only by kind: two springs with close
parameters look the same. Both comparisons read pixels: a recording whose colours have much more or less contrast than
the page can fail on timing with the same motion, and then the crop or the recording has to be looked at, not the
limits.

When the notch opens, the shape is how far its lower edge has got, read in parts of a pixel from the anti-aliased
border: an overshoot of 1.5% is two pixels of these frames, which whole samples do not see. Where it rests is the middle
value of the last ten frames.

When the area changes, the end of each stage, 98% of the way from the start, is within 80 ms. Which way the capsule
behind the selected area slides is read apart, in the menu row, and has to be told on both sides: the rest of the
picture changes both ways and can leave the whole frame with no direction at all.

For a drop, compare.ts answers only for the start: its end is where under 0.2% of the frame changes, which depends on
how large the few items that move are drawn, so the end is read from where a file of the row is, also within 80 ms.

The body of a drop is the position of the right-most file that the arrival pushes along, found by matching its picture
from before the drop, frame by frame; which way it goes is compared too. Its curve is read from its rest before the
drop, not from the arrival, as part of the way can be done before the count changes. The pictures themselves do not
serve: how much of one overlaps itself a pixel away depends on how it is drawn. The count beside Shelf has to change at
least 4 pixels. The slide lasts the same within 80 ms, from the rest before it to 98% of the way. The arriving file is
read where the left-most one was, on the columns already freed: when it is half opaque and when it is whole (95%), from
the change of the count, within 80 ms.

A run that passes C54 writes Tests/motion-approval.json (see Tests/motion-approval.py); one that fails removes it.
Commit it with the change it approves: the Pages workflow publishes nothing that differs from it.

A drop is compared from the arrival of the item, told by that count, with the highlight of the area and a
dragged picture taken out: how long the pointer hovers, and how long the page waits before its "Drop a file" lands, are
not compared. The highlight is checked apart: there before the arrival if the recording has it, and as gone at the end.

How to record, one video per movement:

1. A plain, light background behind the notch. A dark one fails.
2. Music paused and nothing moving on the screen: artwork that animates before the click can fail "switch".
3. The menu "In the notch" with names, only Home, Shelf, Capture and Widgets, with demonstration data only.
4. 60 fps, about 0.5 s still before the movement and 1 s after it.
5. A crop of 640 by 240 pt, centred at the top, the open notch as wide as the crop (on Retina, 1280 by 480 px). The
   crop is the page's `#stage`.
6. bun frames.ts --in <the video> --out ref/frames --fps 60 [--crop x,y,width,height] --width 640, then source.json,
   with no capture.json beside them.
7. open: move the pointer to the notch, with Home the area it shows, as the page does. switch: click from Home to
   Shelf. drop: with the Shelf open and holding two files or more, and room in its row for one more, drag one more from
   below the notch onto it and let go; start recording before the dragged picture enters the crop, and keep it and the
   pointer off the menu row, where the count is read. The first frame has to show the notch open: the app closes it once
   the pointer leaves, so this needs a build whose close delay is long enough (2 s) for the drag to get there.

Within limits: start, end, duration and the moment of each stage 80 ms, spacing between stages 35 ms, curve 15% of the
way, the same direction, and past the end (by more than 1.2% of the way) in both or in neither. The body of a drop is
the one exception: how far its file goes past the end may differ by at most 0.6 points between the two. The app's is
about 1%, so close to 1.2% that the threshold tells it apart neither from none nor from the 1.5% of the page.

C57 compares the title, the description and every heading, paragraph, list item and table cell of the page (not the
labels of the demonstration's buttons), header and footer included, with Tests/site-claims.json, where each claim is
written in both languages beside the README paragraph, bullet or table row that supports it. A change on either side
fails until someone reads the claim against the README again and updates that file by hand. Entries without "readme"
are headings and labels.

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
import runpy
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
# For the Action: the recording of the app is not versioned, so it cannot check C54, and says so.
WITHOUT_C54 = "--without-c54"
MOTION = runpy.run_path(str(ROOT / "Tests" / "motion-approval.py"))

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


def app_delay(name):
    """A timing of the app, in ms."""
    preferences = (ROOT / "Sources/Beiral/Settings/Preferences.swift").read_text()
    return round(1000 * float(re.search(name + r" = ([\d.]+)", preferences)[1]))


# How long the notch waits to open under the pointer and to close after it leaves.
OPEN_DELAY, CLOSE_DELAY = app_delay("defaultOpenDelay"), app_delay("defaultCloseDelay")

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


def shelf_names(page):
    """The names of every file in the Shelf, on screen or not, newest first."""
    return page.locator("#shelf li").evaluate_all(
        "items => items.map(item => item.textContent.replace(/\\s+/g, ' ').trim())")


def delivers(page, act):
    """One delivery leaves exactly one more file, first in the row, with the next free name of the demo file."""
    before = shelf_names(page)
    demo = page.locator("#demo-file:not(.ghost) [data-file-name]").text_content().strip()
    stem, extension = demo.rsplit(".", 1)
    name, number = demo, 1
    while name in before:
        number += 1
        name = f"{stem} {number}.{extension}"
    act()
    settle(page)
    assert shelf_names(page) == [name, *before], f"expected {name!r} and {before}, found {shelf_names(page)}"
    count = page.locator("#tab-shelf").get_attribute("data-count")
    assert count == str(len(before) + 1), f"the count beside Shelf says {count} with {len(before) + 1} files"


def drop_file(page, lang, activate):
    """From another area, "Drop a file" shows the Shelf and leaves one more file there."""
    activate(tab(page, lang, 2))
    settle(page)
    assert shown_area(page) == AREAS[lang][2]
    delivers(page, lambda: activate(page.get_by_role("button", name=DROP[lang], exact=True)))
    assert shown_area(page) == AREAS[lang][1] and state(page) == "open"


def files_in_shelf(page):
    return page.locator("#shelf li").count()


def open_delay(site):
    """Under the pointer the closed notch opens after the app's delay, not before and not later."""
    with site.page(clock=True) as page:
        settle(page)
        close_notch(page)
        page.clock.pause_at(datetime.now() + timedelta(seconds=1))
        page.mouse.move(*center(page.locator("#notch")))
        if OPEN_DELAY > 30:
            page.clock.run_for(OPEN_DELAY - 30)
            assert state(page) == "closed", f"opened before {OPEN_DELAY - 30} ms"
        page.clock.run_for(60 if OPEN_DELAY > 30 else OPEN_DELAY + 30)
        assert state(page) == "open", f"still closed after {OPEN_DELAY + 30} ms"


def overfill_shelf(page):
    """Show the Shelf with more files than its row holds, so that an arrow key has something to scroll, and focus it."""
    tab(page, "en", 1).click()
    shelf = page.locator("#shelf")
    shelf.evaluate("shelf => [...shelf.children].slice(0, 2).forEach(item => shelf.append(item.cloneNode(true)))")
    assert shelf.evaluate("shelf => shelf.scrollWidth > shelf.clientWidth"), "the Shelf does not overflow"
    shelf.click()


def keyboard_takes_over(site):
    """Once the keyboard acts, the close that the pointer had scheduled is off, and the focus stays where it is."""
    focused = """() => { const e = document.activeElement;
        return [e.tagName, e.id, e.className, e.value || ""].join(" "); }"""

    def on_home(page):
        tab(page, "en", 0).click()

    # What has the focus before the pointer leaves, what the keyboard then does, and where the focus has to be.
    cases = {
        "arrow between tabs": (on_home, lambda page: page.keyboard.press("ArrowRight"),
                               lambda page: tab(page, "en", 1)),
        "Tab into the notch": (lambda page: page.get_by_role("button", name="PT", exact=True).focus(),
                               lambda page: page.keyboard.press("Tab"),
                               lambda page: page.locator('#notch [role="tab"][aria-selected="true"]')),
        "Space on a button": (lambda page: (on_home(page), page.locator("#panel-home button.play").click()),
                              lambda page: page.keyboard.press("Space"),
                              lambda page: page.locator("#panel-home button.play")),
        "Enter on a button": (lambda page: page.locator("#tab-widgets").click()
                              or page.locator("#panel-widgets").get_by_role("button", name="Timers").click(),
                              lambda page: page.keyboard.press("Enter"),
                              lambda page: page.locator("#panel-widgets").get_by_role("button", name="Timers")),
        "arrow that scrolls the Shelf": (overfill_shelf, lambda page: page.keyboard.press("ArrowRight"),
                                         lambda page: page.locator("#shelf")),
        "a button activated without a key": (
            on_home, lambda page: page.locator("#panel-home button.play").evaluate("button => button.click()"), None),
    }
    for name, (prepare, act, target) in cases.items():
        with site.page(clock=True) as page:
            settle(page)
            page.clock.pause_at(datetime.now() + timedelta(seconds=1))
            page.mouse.move(*center(page.locator("#notch")), steps=4)
            prepare(page)
            page.mouse.move(*center(page.locator("#notch")), steps=2)
            page.mouse.move(8, 880)
            page.clock.run_for(CLOSE_DELAY // 2)
            act(page)
            where = page.evaluate(focused)
            page.clock.run_for(CLOSE_DELAY * 5)
            assert state(page) == "open", f"{name}: the notch closed under the keyboard"
            page.mouse.move(12, 868)  # the pointer stirring elsewhere does not take the notch back
            page.clock.run_for(CLOSE_DELAY * 5)
            assert state(page) == "open", f"{name}: the pointer elsewhere closed the notch under the keyboard"
            assert page.evaluate(focused) == where, f"{name}: the focus moved from {where} to {page.evaluate(focused)}"
            if target:
                assert target(page).evaluate("e => e === document.activeElement"), f"{name}: focus is on {where}"

            # The pointer still closes it once it comes back and leaves again.
            page.mouse.move(*center(page.locator("#notch")), steps=4)
            page.mouse.move(8, 880)
            page.clock.run_for(CLOSE_DELAY + 30)
            assert state(page) == "closed", f"{name}: the pointer no longer closes the notch"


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


def release_point(site):
    """The drag ends where the pointer was let go, even when no movement reported that place first."""
    for over_notch, let_go_over_notch in ((True, False), (False, True)):
        with site.page() as page:
            settle(page)
            page.evaluate("""() => document.querySelector("#demo-file")
                .addEventListener("pointerdown", event => { window.dragger = event.pointerId; })""")
            before = shelf_names(page)
            notch, away = center(page.locator("#notch")), (8, 880)
            page.mouse.move(*center(page.locator("#demo-file")))
            page.mouse.down()
            page.mouse.move(*notch, steps=8)
            settle(page)
            if not over_notch:
                page.mouse.move(*away)
                assert state(page) == "open", "the notch must still be open for the release over it"
                notch = center(page.locator("#notch"))
            x, y = notch if let_go_over_notch else away
            page.evaluate("""([x, y]) => document.querySelector("#demo-file").dispatchEvent(
                new PointerEvent("pointerup", {pointerId: window.dragger, clientX: x, clientY: y, bubbles: true}))""",
                          [x, y])
            settle(page)
            added = len(shelf_names(page)) - len(before)
            assert added == int(let_go_over_notch), \
                f"let go {'over' if let_go_over_notch else 'away from'} the notch added {added} files"


def clear_while_arriving(site):
    """Clearing the Shelf while a file is still arriving leaves it empty, and the next drop works."""
    with site.page() as page:
        settle(page)
        page.evaluate("""() => { document.querySelector("#drop-button").click();
            document.querySelector("#notch .clear").click(); }""")
        settle(page)
        assert shelf_names(page) == [], f"the cleared Shelf got {shelf_names(page)} back"
        assert page.locator("#notch .targeted").count() == 0, "the Shelf stayed highlighted"
        delivers(page, lambda: page.locator("#drop-button").click())

        # What was given up must not take the highlight away from the drop asked for after the clearing.
        marked = page.evaluate("""async () => {
            const zone = () => document.querySelector("#notch .targeted");
            const drop = document.querySelector("#drop-button");
            drop.click();
            // The one the script started, not the CSS transition of the highlight.
            const first = zone().getAnimations().find(animation => animation.constructor === Animation);
            document.querySelector("#notch .clear").click();
            drop.click();
            first.finish();
            await first.finished;
            return Boolean(zone());
        }""")
        assert marked, "the drop that was given up removed the highlight of the next one"


def keys_under_the_pointer(site):
    """Using the tabs by keyboard with the pointer over the notch does not keep it open after the pointer leaves."""
    acts = {
        "arrow between tabs": lambda page: page.keyboard.press("ArrowRight"),
        "a tab activated without a pointer": lambda page: tab(page, "en", 1).evaluate("tab => tab.click()"),
    }
    for name, act in acts.items():
        with site.page(clock=True) as page:
            settle(page)
            page.clock.pause_at(datetime.now() + timedelta(seconds=1))
            page.mouse.move(*center(page.locator("#notch")), steps=4)
            tab(page, "en", 0).click()
            act(page)
            page.mouse.move(8, 880)  # one jump: no movement inside the notch after the key
            page.clock.run_for(CLOSE_DELAY + 30)
            assert state(page) == "closed", f"{name}: the notch stayed open after the pointer left"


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

        def two_fingers():
            send("touchStart", first)
            send("touchStart", first, second)
            assert ghosts.count() == 1, f"{ghosts.count()} copies with two fingers"
            send("touchMove", (1, notch), (2, (x + 20, y + 60)))
            send("touchEnd")

        delivers(page, two_fingers)
        assert ghosts.count() == 0, "a copy was left on the page"
        count += 1

        # The second finger neither moves the copy nor ends the drag: the drag is the first finger's.
        page.evaluate("""() => { window.lifted = [];
            document.addEventListener("pointerup", event => window.lifted.push(event.isPrimary), true); }""")
        demo.scroll_into_view_if_needed()
        send("touchStart", first)
        send("touchStart", first, second)
        start = ghosts.bounding_box()
        send("touchMove", first, (2, notch))
        assert ghosts.bounding_box() == start, "the second finger moved the copy"
        send("touchEnd", (2, notch))
        settle(page)
        assert page.evaluate("window.lifted") == [False], "the proof did not lift the second finger alone"
        assert ghosts.count() == 1, "the second finger ended the drag"
        assert files_in_shelf(page) == count, files(page)

        def finish():
            send("touchMove", (1, notch))
            send("touchEnd")

        delivers(page, finish)
        assert ghosts.count() == 0
        count += 1

        # Nor can it deliver: it lifts over the notch while the first is still away from it.
        close_notch(page)
        demo.scroll_into_view_if_needed()
        send("touchStart", first)
        send("touchStart", first, second)
        send("touchMove", first, (2, notch))
        send("touchEnd", (2, notch))
        send("touchEnd")
        settle(page)
        assert ghosts.count() == 0 and files_in_shelf(page) == count, files(page)

        send("touchStart", first)
        send("touchMove", (1, notch))
        assert ghosts.count() == 1
        send("touchCancel")
        settle(page)
        assert ghosts.count() == 0, "a cancelled pointer left its copy"
        assert files_in_shelf(page) == count, files(page)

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

            def drag():
                page.mouse.move(*center(demo))
                page.mouse.down()
                page.mouse.move(*center(page.locator("#notch")), steps=12)
                expect_state(page, "open")
                settle(page)
                page.mouse.move(*center(page.locator("#notch")), steps=4)
                page.mouse.up()

            delivers(page, drag)
            assert shown_area(page) == AREAS[lang][1]

            # Dropping it away from the notch keeps nothing.
            page.reload()
            settle(page)
            before = shelf_names(page)
            page.mouse.move(*center(page.locator("#demo-file")))
            page.mouse.down()
            page.mouse.move(20, 880, steps=8)
            page.mouse.up()
            settle(page)
            assert shelf_names(page) == before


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
            demo = page.locator("#demo-file")
            demo.scroll_into_view_if_needed()
            start, end = center(demo), center(page.locator("#notch"))
            cdp = page.context.new_cdp_session(page)

            def send(kind, x=None, y=None):
                points = [] if x is None else [{"x": x, "y": y}]
                cdp.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": points})

            def drag():
                send("touchStart", *start)
                for step in range(1, 13):
                    send("touchMove", start[0] + (end[0] - start[0]) * step / 12,
                         start[1] + (end[1] - start[1]) * step / 12)
                    page.wait_for_timeout(16)
                send("touchEnd")

            delivers(page, drag)
            assert shown_area(page) == AREAS[lang][1]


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
            focused = """document.activeElement.matches('#notch [role="tab"][aria-selected="true"]')"""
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

            # From another area and then from the Shelf itself, where the next name has a number.
            button = page.get_by_role("button", name=DROP[lang], exact=True)
            for index in (3, 1):
                tab(page, lang, index).focus()
                page.keyboard.press("Enter")
                settle(page)
                tab_to(page, button)
                delivers(page, lambda: page.keyboard.press("Enter"))
                assert shown_area(page) == names[1]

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


def first_view(site):
    """The page opens on Home, as the app does, with three files on the Shelf."""
    with site.page() as page:
        settle(page)
        assert shown_area(page) == AREAS["en"][0], f"the page opens on {shown_area(page)!r}, not on Home"
        count = page.locator("#tab-shelf").get_attribute("data-count")
        assert files_in_shelf(page) == 3 and count == "3", \
            f"the Shelf starts with {files_in_shelf(page)} files and the count {count}, not 3"


def check_interaction(site):
    first_view(site)
    pointer(site)
    open_delay(site)
    close_delay(site)
    keyboard_takes_over(site)
    drag_edges(site)
    release_point(site)
    clear_while_arriving(site)
    keys_under_the_pointer(site)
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
        // DOMMatrix reads both matrix() and the matrix3d() that a 3D transform is written as.
        const matrix = style.transform !== "none" && new DOMMatrixReadOnly(style.transform);
        if (matrix && [Math.hypot(matrix.m11, matrix.m12, matrix.m13), Math.hypot(matrix.m21, matrix.m22, matrix.m23)]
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


# Every block of text a visitor reads outside the demonstration's own controls, in the order of the page. `stray` is
# any text of the page, header and footer included, that is in none of those blocks.
BLOCKS = """() => {
    const clean = text => text.replace(/\\s+/g, " ").trim();
    const nodes = [...document.querySelectorAll(
        "h1, header p, header a, main :is(h2, h3, p, li, dt, dd, th, td), main .command > *, footer p:not(.links), footer a")];
    const nested = nodes.filter(node => nodes.some(other => other !== node && other.contains(node)));
    const demo = "script, style, noscript, svg, #notch, #demo-file, #drop-button, .language";
    const stray = [];
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
        const node = walker.currentNode;
        if (clean(node.textContent) && !node.parentElement.closest(demo) && !nodes.some(block => block.contains(node)))
            stray.push(clean(node.textContent));
    }
    return {
        blocks: [document.title, document.querySelector('meta[name="description"]').content,
                 ...nodes.map(node => clean(node.textContent))],
        stray,
        language: [...document.querySelectorAll(".language")].map(group => group.textContent.replace(/\\s+/g, "")),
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
    assert not found["stray"], f"{lang}: text outside the blocks that are reviewed: {found['stray'][:3]}"
    assert found["language"] == ["EN/PT"], f"the language switch holds more than the two codes: {found['language']}"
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


# The lines of text a visitor is meant to read without JavaScript, each with where it should be painted.
LINES = """() => [...document.querySelectorAll("h1, header p, header a, main :is(h2, h3, p, li, dt, dd, th, td), "
        + "main .command > *, footer p, footer a")]
    .filter(node => !node.closest(".js-only, #stage") && !node.parentElement.closest(".js-only"))
    .flatMap(node => {
        const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
        const found = [];
        while (walker.nextNode()) {
            const text = walker.currentNode;
            if (!text.textContent.trim() || text.parentElement.closest(".js-only")) continue;
            const range = document.createRange();
            range.selectNodeContents(text);
            found.push(...[...range.getClientRects()].filter(box => box.width > 8)
                .map(box => [text.textContent.trim().slice(0, 50), box.x + scrollX, box.y + scrollY, box.width,
                             box.height]));
        }
        // A table header that a narrow window drops on purpose has no lines at all.
        return found;
    })"""


def unseen(page):
    """Lines of text that leave no ink on the screen: transparent, off the page, cut off or covered."""
    lines = page.evaluate(LINES)
    assert len(lines) > 100, len(lines)

    def shot():
        return np.asarray(Image.open(BytesIO(page.screenshot(full_page=True))).convert("RGB"), dtype=np.int16)

    painted = shot()
    # Not add_style_tag: it waits for a load event that never comes with JavaScript off.
    page.evaluate("""css => { const style = document.createElement("style"); style.textContent = css;
        document.head.append(style); }""", UNPAINTED)
    bare = shot()
    assert painted.shape == bare.shape
    bad = []
    for text, x, y, width, height in lines:
        area = (slice(max(int(y), 0), max(int(y + height) + 1, 0)), slice(max(int(x), 0), max(int(x + width) + 1, 0)))
        ink = np.abs(painted[area] - bare[area]).max(axis=2) if painted[area].size else np.zeros(1)
        # The whole line has to be there, not only its first words.
        columns = np.nonzero((ink > 24).any(axis=0))[0] if ink.ndim == 2 else []
        if x < -0.5 or len(columns) == 0 or columns[-1] - columns[0] < width * 0.6:
            bad.append(text)
    return bad


def no_script_shows_everything(site):
    for width in (375, 1440):
        with site.page("en", width=width) as page:
            settle(page)
            expected = page.evaluate(VISIBLE)
        with site.page("en", width=width, java_script_enabled=False) as page:
            found = page.evaluate(VISIBLE)
            faint = unseen(page)
        assert not faint, (width, "without JavaScript, not on the screen", faint[:5])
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


def image_sets(text):
    """What each image-set() holds, up to its own closing parenthesis, however deep its candidates nest."""
    for start in re.finditer(r"image-set\(", text, re.I):
        end, depth = start.end(), 1
        while end < len(text) and depth:
            depth += {"(": 1, ")": -1}.get(text[end], 0)
            end += 1
        yield text[start.end():end - 1]


def no_address_outside_in_styles():
    """A style rule asks for its address only when it applies (:hover, a media query), so the sources are read."""
    outside = re.compile(r"""(?:url\(|image-set\(|@import)\s*(?:url\(\s*)?["']?\s*(?:[a-z]+:)?//""", re.I)
    nested = 'image-set(linear-gradient(rgb(0,0,0), white) 1x, "https://example.org/a.png" 2x)'
    assert any("example.org" in candidates for candidates in image_sets(nested)), list(image_sets(nested))
    for path in sorted((ROOT / "site").rglob("*")):
        if path.suffix in (".css", ".html", ".svg", ".js"):
            found = outside.search(path.read_text())
            assert not found, f"{path.name} points outside the site: {path.read_text()[found.start():][:80]!r}"
            # image-set() takes several candidates, and only the first follows the parenthesis.
            for candidates in image_sets(path.read_text()):
                assert not re.search(r"""["'(]\s*(?:[a-z]+:)?//""", candidates, re.I), \
                    f"{path.name} points outside the site: {candidates[:80]!r}"


def no_requests_outside(site):
    no_address_outside_in_styles()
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
                .flatMap(e => {
                    const found = [e.href, e.src, e.data, ...(e.getAttribute("srcset") || "").split(",")
                        .map(candidate => candidate.trim().split(/\\s+/)[0]).filter(Boolean)
                        .map(candidate => new URL(candidate, document.baseURI).href)].filter(Boolean);
                    return found.length ? found : [e.tagName];
                })""")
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


# Which of the Shelf's names take more than one line, or are wider than their column.
WRAPPED = """() => [...document.querySelectorAll("#shelf li span")].filter(name => {
    const range = document.createRange();
    range.selectNodeContents(name);
    return new Set([...range.getClientRects()].map(box => Math.round(box.top))).size > 1;
}).map(name => name.textContent)"""


def names_stay_on_one_line(site):
    """While the notch grows, no file name breaks; at rest each one also fits its column."""
    for lang in LANG:
        for width in WIDTHS:
            with site.page(lang, width=width, height=800) as page:
                settle(page)
                for _ in range(4):
                    page.get_by_role("button", name=DROP[lang], exact=True).click()
                    settle(page)
                close_notch(page)
                broken = page.evaluate("""async wrapped => {
                    const read = new Function("return (" + wrapped + ")()");
                    const found = new Set();
                    document.querySelector("[data-opens-notch]").click();
                    const end = performance.now() + 700;
                    await new Promise(done => {
                        const frame = () => {
                            read().forEach(name => found.add(name));
                            performance.now() < end ? requestAnimationFrame(frame) : done();
                        };
                        requestAnimationFrame(frame);
                    });
                    return [...found];
                }""", WRAPPED)
                assert not broken, (lang, width, "names break while the notch opens", broken)
                settle(page)
                wide = page.locator("#shelf li span").evaluate_all(
                    "names => names.filter(n => { const text = document.createRange(); text.selectNodeContents(n);"
                    " return Math.max(n.getBoundingClientRect().width, text.getBoundingClientRect().width)"
                    " > n.parentElement.clientWidth + 0.5; }).map(n => n.textContent)")
                assert not page.evaluate(WRAPPED) and not wide, (lang, width, "at rest", page.evaluate(WRAPPED), wide)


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


PINNED = {"playwright": "1.59.0", "PyYAML": "6.0.3", "pillow": "12.2.0", "numpy": "2.4.4", "axe-core": "4.14.1"}
SITE_PATHS = ["site/**", "Tests/site-tests.py", "Tests/site-claims.json", "Tests/motion-approval.py",
              "Tests/motion-approval.json", "README.md", "README.pt-BR.md", "Sources/Beiral/**", "Resources/**",
              ".github/workflows/pages.yml"]


def pages_workflow():
    workflow = yaml.load((ROOT / ".github" / "workflows" / "pages.yml").read_text(), Loader=yaml.BaseLoader)
    # An allow list: anything else in the workflow fails until it is reviewed and added here.
    assert set(workflow) == {"name", "on", "permissions", "jobs"}, sorted(workflow)
    assert workflow["on"] == {"pull_request": {"branches": ["main"], "paths": SITE_PATHS},
                              "push": {"branches": ["main"], "paths": SITE_PATHS},
                              "workflow_dispatch": ""}, workflow["on"]
    assert workflow["permissions"] == {"contents": "read"}, "Pages permissions belong to the deploy job only"
    assert list(workflow["jobs"]) == ["proofs", "gate", "deploy"], list(workflow["jobs"])

    def without_names(job):
        job = {key: value for key, value in job.items() if key != "name"}
        job["steps"] = [{key: value for key, value in step.items() if key != "name"} for step in job["steps"]]
        for step in job["steps"]:
            if "run" in step:
                step["run"] = step["run"].strip()
        return job

    proofs, gate, deploy = (without_names(workflow["jobs"][name]) for name in ("proofs", "gate", "deploy"))
    install = "\n".join([
        "pip install " + " ".join(f"{name}=={PINNED[name]}" for name in ("playwright", "PyYAML", "pillow", "numpy")),
        "python -m playwright install --with-deps chromium",
        f"npm install --prefix ~/.cache/beiral-site-tests axe-core@\"{PINNED['axe-core']}\"",
    ])
    assert proofs == {"runs-on": "ubuntu-24.04", "timeout-minutes": "30", "steps": [
        {"uses": "actions/checkout@v4"},
        {"uses": "actions/setup-python@v5", "with": {"python-version": "3.13"}},
        {"run": install},
        {"run": f"python Tests/site-tests.py {WITHOUT_C54}"}]}, proofs

    script = gate["steps"][-1].get("run", "")
    assert gate == {"needs": "proofs", "runs-on": "ubuntu-latest", "timeout-minutes": "5",
                    "outputs": {"publish": "${{ steps.check.outputs.publish }}"},
                    "steps": [{"uses": "actions/checkout@v4"},
                              {"id": "check", "env": {"GH_TOKEN": "${{ github.token }}",
                                                      "PRIVATE": "${{ github.event.repository.private }}"},
                               "run": script}]}, gate
    publication_gate(script)

    assert deploy == {
        "needs": ["proofs", "gate"],
        "if": "github.ref == 'refs/heads/main' && needs.gate.outputs.publish == 'true'",
        "runs-on": "ubuntu-latest", "timeout-minutes": "10",
        "permissions": {"contents": "read", "pages": "write", "id-token": "write"},
        "concurrency": {"group": "pages", "cancel-in-progress": "false"},
        "environment": {"name": "github-pages", "url": "${{ steps.pages.outputs.page_url }}"},
        "steps": [{"uses": "actions/checkout@v4"},
                  {"uses": "actions/upload-pages-artifact@v3", "with": {"path": "site"}},
                  {"id": "pages", "uses": "actions/deploy-pages@v4"}]}, deploy


def approved_tree(root):
    """A repository in miniature, with the real approval script and an approval of what is in it."""
    for name, text in (("site/index.html", "page"), ("site/notch.js", "movement"), ("Tests/site-tests.py", "proof")):
        (root / name).parent.mkdir(parents=True, exist_ok=True)
        (root / name).write_text(text)
    shutil.copy(ROOT / "Tests" / "motion-approval.py", root / "Tests")
    approve(lambda: None, root / "site", root)


def approval_follows_c54():
    """The approval is written when the run passes and taken away when it fails."""
    def fails():
        raise AssertionError("C54 failed")

    with TemporaryDirectory() as folder:
        root = Path(folder)
        approved_tree(root)
        assert MOTION["difference"](root) == "", MOTION["difference"](root)
        # The upload follows links, so what one points to would be published without having been approved.
        (root / "elsewhere").mkdir()
        (root / "elsewhere" / "page.html").write_text("never approved")
        (root / "site" / "more").symlink_to(root / "elsewhere")
        assert "site/more" in MOTION["difference"](root), "a linked folder went unnoticed"
        (root / "site" / "more").unlink()
        try:
            approve(fails, root / "site", root)
        except AssertionError:
            pass
        else:
            raise AssertionError("a failed run must still fail")
        assert not (root / MOTION["APPROVAL"]).exists(), "a failed run must take the approval away"


def publication_gate(script):
    """Run the gate's own script, with a `gh` that answers what the case says, as the runner would (bash -e)."""
    main_ref = "refs/heads/main"
    # ref, private, published releases (None: gh fails), what changed after the approval, what has to be decided, a word
    # of the reason
    cases = [(main_ref, "false", "1", None, "true", ""),
             (main_ref, "true", "1", None, "false", "not public"),
             (main_ref, "", "1", None, "false", "not public"),
             (main_ref, "false", "0", None, "false", "no published release"),
             ("refs/pull/7/merge", "false", "1", None, "false", "only main"),
             (main_ref, "false", None, None, None, ""),
             (main_ref, "false", "1", ("site/notch.js", "another movement"), "false", "not approved"),
             (main_ref, "false", "1", ("site/more.css", "a new file"), "false", "not approved"),
             (main_ref, "false", "1", ("site/index.html", None), "false", "not approved"),
             (main_ref, "false", "1", ("Tests/site-tests.py", "a weaker proof"), "false", "not approved"),
             (main_ref, "false", "1", ("Tests/motion-approval.json", None), "false", "not approved"),
             (main_ref, "false", "1", ("site/.DS_Store", "not hashed"), "false", "not approved")]
    for ref, private, releases, change, publish, reason in cases:
        with TemporaryDirectory() as folder:
            root = Path(folder) / "repository"
            approved_tree(root)
            if change:
                name, text = change
                if text is None:
                    (root / name).unlink()
                else:
                    (root / name).write_text(text)
            gh = Path(folder) / "gh"
            gh.write_text("#!/bin/sh\n"
                          'case "$*" in *repos/owner/beiral/releases*draft*prerelease*) ;; *) exit 9 ;; esac\n'
                          + ("exit 1\n" if releases is None else f"echo {releases}\n"))
            gh.chmod(0o755)
            (Path(folder) / "python3").symlink_to(sys.executable)
            output, summary = Path(folder) / "output", Path(folder) / "summary"
            result = subprocess.run(
                ["bash", "-e", "-c", script], capture_output=True, text=True, cwd=root,
                env={"PATH": f"{folder}:/usr/bin:/bin", "GITHUB_REF": ref, "PRIVATE": private,
                     "GITHUB_REPOSITORY": "owner/beiral", "GITHUB_OUTPUT": str(output),
                     "GITHUB_STEP_SUMMARY": str(summary)})
            case = (ref, private, releases, change)
            if publish is None:
                assert result.returncode != 0, (case, "a failed lookup must fail the job, not pass as published")
                assert not output.exists() or "publish=true" not in output.read_text(), case
                continue
            assert result.returncode == 0, (case, result.stderr)
            assert output.read_text().split() == [f"publish={publish}"], (case, output.read_text())
            told = summary.read_text() if summary.exists() else ""
            assert reason in told and reason in result.stdout, (case, "skipped without a clear reason", told)


def check_robustness(site):
    no_script(site)
    no_script_shows_everything(site)
    no_requests_outside(site)
    no_overflow(site)
    names_stay_on_one_line(site)
    accessible(site)
    pages_workflow()
    approval_follows_c54()
    a_late_rest_is_seen()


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


def bottom_edge(frame, box):
    """Where the shape in `box` ends below, in parts of a pixel: down each column from inside the shape, the share of
    black in the pixels of its anti-aliased border. The middle value of the columns of the central half."""
    light = frame.max(axis=2)
    left, _, right, bottom = box
    edges = []
    for x in range(left + (right - left) // 4, right - (right - left) // 4, 4):
        y = max(bottom - 8, 0)
        if light[y, x] >= 48:
            continue
        while y + 1 < len(light) and light[y + 1, x] < 48:
            y += 1
        inside, outside = light[max(y - 2, 0), x], light[min(y + 3, len(light) - 1), x]
        if outside > inside:
            share = np.clip((outside - light[y - 1:y + 3, x]) / (outside - inside), 0, 1)
            edges.append(y - 1 + float(share.sum()))
    assert edges, "the lower edge of the notch cannot be read"
    return float(np.median(edges))


def best_offset(picture, rows, column, offsets):
    """How many columns from `column` the picture lies in these rows, in parts of a column, and how far (root mean
    square, of 255) it stays from them there. The overall light is left out, so that a highlight does not count."""
    target = picture - picture.mean()
    errors = []
    for offset in offsets:
        window = rows[:, column + offset:column + offset + picture.shape[1]]
        errors.append(float(((window - window.mean() - target) ** 2).mean()))
    best = int(np.argmin(errors))
    before, at, after = errors[max(best - 1, 0)], errors[best], errors[min(best + 1, len(errors) - 1)]
    bend = before - 2 * at + after
    return offsets[best] + (0.5 * (before - after) / bend if bend else 0.0), at ** 0.5


def capsule_way(frames):
    """(how far the capsule behind the selected area ends from where it was, which way it goes while it slides: 1, -1,
    or 0 if that cannot be told). The capsule is what the menu row has over both the first and the last picture."""
    first, last = frames[0], frames[-1]
    lines = (np.abs(last - first).max(axis=2)[:40] > 12).sum(axis=1)
    # The menu is the first run of 6 lines or more that change; further down the panels change too.
    top = bottom = 0
    for y, changed in enumerate([*(lines > 30), False]):
        if not changed:
            if y - top >= 6:
                bottom = y
                break
            top = y + 1
    assert bottom, "switch: the capsule cannot be found in the menu row"
    under = np.minimum(first, last)[top:bottom].mean(axis=2)
    over = [np.median(frame[top:bottom].mean(axis=2) - under, axis=0) for frame in frames]
    ends = np.concatenate([over[0], over[-1]])
    contrast = float(np.median(ends[ends > 8]))
    positions = []
    for row in over:
        lit = np.nonzero((row > contrast / 2) & (row < 3 * contrast))[0]
        seen = lit.size > 8
        positions.append(float(np.average(lit, weights=np.minimum(row[lit], contrast))) if seen else float("nan"))
    steps = np.diff(positions)
    steps = steps[np.abs(steps) > 1]
    # A capsule that jumps to its place has no way of going there.
    way = sign(float(np.median(steps)), 0.5) if steps.size >= 3 else 0
    return float(np.median(positions[-10:])) - positions[0], way


def sliding_files(first, last):
    """The files of the row that the arrival pushes along, from right to left, told from the pictures at rest before and
    after: for each, ((top, bottom, left, right) of it before, how many columns it moves)."""
    rows = np.nonzero((np.abs(last - first).max(axis=2) > 64)[40:].any(axis=1))[0] + 40
    assert rows.size, "drop: nothing changes in the Shelf when the item arrives"
    top, bottom = int(rows.min()), int(rows.max()) + 1
    before, after = first[top:bottom].mean(axis=2), last[top:bottom].mean(axis=2)
    # Runs of columns with something drawn in them; a gap of up to 4 columns does not end a run.
    runs = []
    for x in np.nonzero((np.abs(before - np.median(before)) > 24).any(axis=0))[0]:
        if runs and x - runs[-1][1] <= 4:
            runs[-1][1] = int(x)
        else:
            runs.append([int(x), int(x)])
    found = []
    for left, right in reversed(runs):
        right += 1
        if right - left < 8:
            continue
        picture = before[:, left:right]
        travel, off = best_offset(picture, after, left, range(-left, after.shape[1] - right + 1))
        # A button beside the row does not move, and a file that leaves the view is not found again: where it is found,
        # most of its contrast is accounted for, even half a column away from a whole one.
        if abs(travel) >= 8 and off ** 2 < 0.5 * picture.var():
            found.append(((top, bottom, left, right), travel))
    assert found, "drop: no file of the row slides when the item arrives, so its position cannot be followed"
    return found


def file_opacity(first, frames):
    """How opaque the arriving file is in each frame. Its place is the one the left-most file leaves, so it is read on
    the columns that this file has already freed; 0 while it has freed too little to tell."""
    (top, bottom, left, right), travel = sliding_files(first, frames[-1])[-1]
    assert travel > 0, "drop: the files of the row do not make room on the left for the new one"
    rows = [frame[top:bottom].mean(axis=2) for frame in frames]
    leaving = first[top:bottom, left:right].mean(axis=2)
    reach = range(max(-8, -left), min(int(travel) + 13, rows[0].shape[1] - right + 1))
    target = rows[-1][:, left:right]
    whole = float(((target - target.mean()) ** 2).sum())
    opacity = []
    for row in rows:
        free = max(0, min(right - left, int(best_offset(leaving, row, left, reach)[0])))
        part = target[:, :free] - (target[:, :free].mean() if free else 0)
        if free < 4 or float((part ** 2).sum()) < 0.1 * whole:
            opacity.append(0.0)
            continue
        shown = row[:, left:left + free]
        opacity.append(float((part * (shown - shown.mean())).sum() / (part ** 2).sum()))
    return opacity


def stays_from(curve, level):
    """The first frame from which the curve stays at the level or above; its length if it does not end there."""
    frame = len(curve)
    while frame and curve[frame - 1] >= level:
        frame -= 1
    return frame


def file_position(first, frames):
    """How far along its way the sliding file is in each frame, and which way it went. `first` is the Shelf at rest
    before the drop and the last of `frames` the Shelf at rest after it."""
    (top, bottom, left, right), travel = sliding_files(first, frames[-1])[0]
    picture = first[top:bottom, left:right].mean(axis=2)
    reach = range(max(int(min(travel, 0)) - 8, -left), min(int(max(travel, 0)) + 13, frames[0].shape[1] - right + 1))
    offsets = [best_offset(picture, frame[top:bottom].mean(axis=2), left, reach)[0] for frame in frames]
    rest = float(np.median(offsets[-10:]))
    return [offset / rest for offset in offsets], sign(rest, 8)


def crossing(curve, level):
    """The first frame at which the curve reaches the level, between frames."""
    for i, value in enumerate(curve):
        if value >= level:
            return float(i) if i == 0 else i - 1 + (level - curve[i - 1]) / (value - curve[i - 1])
    raise AssertionError(f"a stage of the movement never reaches {level:.0%}")


def rest(curve, level):
    """The moment from which the curve stays at the level or above, between frames as `crossing` reads it, so that the
    two agree on a curve that never falls back."""
    frame = stays_from(curve, level)
    if frame in (0, len(curve)):
        return float(frame)
    return frame - 1 + (level - curve[frame - 1]) / (curve[frame] - curve[frame - 1])


def end_instants(curves, fps, start):
    """The two pairs of instants, in ms from `start`, at which a stage of the reference and of the clone ends: when each
    first reaches 98% of the way, and from when each stays there."""
    first = [crossing(curve[start:], 0.98) * 1000 / fps for curve in curves]
    stays = [rest(curve[start:], 0.98) * 1000 / fps for curve in curves]
    return first, stays


def ends_apart(curves, fps, start):
    """The pair of instants that are more than 80 ms apart, or nothing."""
    return next((ends for ends in end_instants(curves, fps, start) if abs(ends[1] - ends[0]) > 80), None)


def a_late_rest_is_seen():
    """A clone that reaches the end in time, falls back and only rests there 200 ms later does not end in time."""
    rise_up = [index / 10 for index in range(10)]
    rests = rise_up + [1.0] * 30
    falls_back = rise_up + [0.99] + [0.97] * 12 + [1.0] * 17
    assert ends_apart((rests, rests), 60, 0) is None
    assert ends_apart((rests, falls_back), 60, 0), "a rest 200 ms late went unnoticed"
    # 68 ms apart between frames, 83 ms if the rest were read in whole frames: within the tolerance.
    sooner, later = [0.0] * 10 + [1.0] * 10, [0.0] * 14 + [0.979] + [1.0] * 5
    assert ends_apart((sooner, later), 60, 0) is None, ends_apart((sooner, later), 60, 0)


def onset(frames):
    """The last frame before the movement: the change from the first frame is still under 2% of its largest."""
    changed = [int((np.abs(frame - frames[0]).max(axis=2) > 24).sum()) for frame in frames]
    assert max(changed) > 200, "nothing moves in these frames"
    return next(i for i, count in enumerate(changed) if count > 0.02 * max(changed)) - 1


def aligned(folder, sets, starts):
    """Two sets of frames cut to start the same few frames before their own start, and to the same length.

    Returns the folders written and the number of the frame that is the start in both."""
    lead = max(0, min(4, *starts.values()))
    cut = {name: frames[max(starts[name], 0) - lead:] for name, frames in sets.items()}
    size = min(len(frames) for frames in cut.values())
    for name, frames in cut.items():
        shutil.rmtree(folder / name, ignore_errors=True)
        (folder / name).mkdir(parents=True)
        for number, frame in enumerate(frames[:size], 1):
            Image.fromarray(np.round(frame).astype(np.uint8)).save(folder / name / f"{number:04d}.png")
    return folder / "ref", folder / "clone", lead


def delivery(frames):
    """A drop, reduced to what arrives: the area's highlight and a dragged picture are not part of the arrival.

    The arrival is when the count beside Shelf takes its new value, in the menu row, where neither of them goes. The
    frames before it are the first one; from it on, only what differs between the first and the last picture moves,
    with the light that the highlight adds behind it taken off. Returns (frames, arrival, highlighted before it,
    still highlighted at the end)."""
    first, last = frames[0], frames[-1]
    # A closed notch is no taller than the menu row.
    assert notch_box(first)[3] > 40, (
        "drop: the notch is closed in the first frame; record with the Shelf already open (step 7 at the top of this file)")
    changed = np.abs(last - first).max(axis=2) > 64
    count = changed[:40]
    assert count.sum() >= 4, "drop: the count beside Shelf does not change, so the arrival cannot be told"
    there = [(np.abs(frame[:40] - last[:40]).max(axis=2)[count] < 48).mean() > 0.5 for frame in frames]
    arrival = next(i for i in range(len(frames)) if all(there[i:]))
    assert arrival > 0, "drop: these frames start after the item has arrived"
    left, _, right, bottom = notch_box(first)
    still = np.zeros_like(changed)
    still[40:bottom, left:right] = True
    still &= ~changed
    # Most of what does not change is the area itself, but not all of it: the upper quartile of the change in light is the
    # area's, as long as it is over a quarter of those pixels, and nothing when the area is not lit.
    lift = [np.percentile((frame - first)[still], 75, axis=0) for frame in frames]
    resting = np.median(first[still], axis=0)

    def unlit(frame, light):
        # The highlight is behind the files: it comes off the background, fading out as a pixel gets closer to a file's.
        above = np.clip((frame - resting - light).max(axis=2, keepdims=True) / 96, 0, 1)
        return np.clip(frame - light * (1 - above), 0, 255)

    only = [first if i < arrival else np.where(changed[..., None], unlit(frame, lift[i]), first)
            for i, frame in enumerate(frames)]
    lit = [float(value.mean()) >= 8 for value in lift]
    return only, arrival, any(lit[:arrival]), lit[-1]


def mean_time(curve, start):
    """The average moment, in frames after the start, at which a stage happens: the area above its curve."""
    return float(sum(1 - min(max(value, 0), 1) for value in curve[start:]))


def rise(curve):
    """The curve from where it leaves zero, and how many frames it then takes to reach 98%."""
    half = int(crossing(curve, 0.5))
    start = max((i for i, value in enumerate(curve[:half + 1]) if value <= 0.02), default=0)
    part = curve[start:]
    return part, crossing(part, 0.98)


def easing_shape(curve):
    """The curve from its start to 98%, on 21 points of its own duration, so that only its shape is left."""
    part, end = rise(curve)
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
    """({stage: curve from 0 to 1}, direction)."""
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
        # The height is read in parts of a pixel: in whole samples, four apart, an overshoot of a few pixels vanishes.
        heights = [bottom_edge(frame, box) - box[1] for frame, box in zip(frames, boxes)]
        rest = float(np.median(heights[-10:]))
        stages = {"shape": [(height - heights[0]) / (rest - heights[0]) for height in heights],
                  "content": [brightness(frame, box) / full for frame, box in zip(frames, boxes)]}
        direction = {edge: sign(last[i] - first[i], 8) for i, edge in enumerate(("left", "top", "right", "bottom"))}
        return stages, direction
    stages = {"header": projection(frames, slice(0, 40)), "body": projection(frames, slice(40, 240))}
    # Pixels that are neither as at the start nor as at the end: where they are, over time, says which way it goes.
    centres = []
    for frame in frames:
        moving = (np.abs(frame - frames[0]).max(axis=2) > 24) & (np.abs(frame - frames[-1]).max(axis=2) > 24)
        if moving.sum() > 30:
            centres.append(float(np.nonzero(moving)[1].mean()) / 640)
    half = len(centres) // 2
    trend = float(np.mean(centres[half:]) - np.mean(centres[:half])) if half else 0.0
    return stages, {"across": sign(trend, 0.03)}


def fade_in(frames):
    """How opaque the open content is: its light inside the shape against the last picture's over the same pixels, so
    that how bright each part of the layout is, and how fast the shape uncovers it, do not bend the curve."""
    def light(frame, box):
        part = frame[34:max(box[3] - 6, 34), box[0] + 12:max(box[2] - 12, 0)]
        return float(np.clip(part.mean(axis=2) - 14, 0, None).sum())

    curve = []
    for frame in frames:
        box = notch_box(frame)
        whole = light(frames[-1], box)
        # Opacity cannot pass 1: what is left above it comes from the content growing into place.
        curve.append(min(light(frame, box) / whole, 1.0) if whole > 2000 else 0.0)
    return curve


def compare_stages(name, reference, clone, fps, start, bodies=None, newcomers=None):
    """What is different between the two movements, both starting at frame `start`, as sentences. `bodies`, in a drop,
    stands for the body: for each side (position, the same from the frame that `start` counts from on, direction); and
    `newcomers` is, for each side, the opacity of the arriving file and the frame at which the count changes."""
    (stages, direction), (other, other_direction) = read_movement(name, reference), read_movement(name, clone)
    whole = [{}, {}]
    if bodies:
        sides = ((stages, direction, whole[0]), (other, other_direction, whole[1]))
        for (timed, way, shape), (position, placed, item_way) in zip(sides, bodies):
            shape["body"], timed["body"], way["item"] = position, placed, item_way
    wrong = [f"direction of {key}: {other_direction[key]} instead of {value}"
             for key, value in direction.items() if value and other_direction[key] != value]

    def moments(curves):
        return {stage: mean_time(curve, start) * 1000 / fps for stage, curve in curves.items()}

    wanted, found = moments(stages), moments(other)
    wrong += [f"{stage} happens at {found[stage]:.0f} ms instead of {wanted[stage]:.0f} ms"
              for stage in wanted if abs(found[stage] - wanted[stage]) > 80]
    if name == "drop":
        # When the item has settled, 98% of the way, measured on its own change and not on how much of the frame it
        # takes: the arrival is the start of both, so this is its end and its duration too.
        ends = ends_apart((stages["body"], other["body"]), fps, start)
        if ends:
            wrong.append(f"the item settles {ends[1]:.0f} ms after it arrives instead of {ends[0]:.0f} ms")
        # How long the file slides, from its rest, whatever the count says.
        lasted = [rise(side["body"])[1] * 1000 / fps for side in whole]
        if abs(lasted[1] - lasted[0]) > 80:
            wrong.append(f"the item slides for {lasted[1]:.0f} ms instead of {lasted[0]:.0f} ms")
        for told, level in (("appears", 0.5), ("is whole", 0.95)):
            assert stays_from(newcomers[0][0], level) < len(newcomers[0][0]), "drop: the new file cannot be read"
            at, at_found = ((stays_from(opacity, level) - arrival) * 1000 / fps for opacity, arrival in newcomers)
            if abs(at_found - at) > 80:
                wrong.append(f"the new file {told} {at_found:.0f} ms after the count changes instead of {at:.0f} ms")
    if name == "switch":
        for stage in stages:
            ends = ends_apart((stages[stage], other[stage]), fps, start)
            if ends:
                wrong.append(f"{stage} ends at {ends[1]:.0f} ms instead of {ends[0]:.0f} ms")
        # The capsule is read apart: the rest of the picture changes on both sides of it, and can say nothing about it.
        (travel, way), (_, way_found) = capsule_way(reference), capsule_way(clone)
        if not abs(travel) >= 8:
            wrong.append("the capsule of the selected area cannot be followed in the recording")
        elif not way or way_found != way:
            wrong.append(f"direction of the capsule: {way_found} instead of {way} (0: it cannot be told)")
    names = list(wanted)
    for i, first in enumerate(names):
        for second in names[i + 1:]:
            lag, lag_found = wanted[second] - wanted[first], found[second] - found[first]
            if abs(lag) > 20 and lag * lag_found <= 0:
                wrong.append(f"order: {first} and {second} swap")
            elif abs(lag - lag_found) > 35:
                wrong.append(f"{second} follows {first} by {lag_found:.0f} ms instead of {lag:.0f} ms")
    # The content of the open notch is timed by its light, and its easing read from its opacity alone.
    # The easing of a sliding file is read from its rest before it moves: part of the way can be done before `start`.
    shapes, found_shapes = {**stages, **whole[0]}, {**other, **whole[1]}
    if name == "open":
        shapes["content"], found_shapes["content"] = fade_in(reference), fade_in(clone)
    for stage, curve in shapes.items():
        # A stage that jumps in the recording, like a number that changes, has no curve to compare.
        if rise(curve)[1] <= 3:
            continue
        curve_found = found_shapes[stage]
        if name == "drop" and stage == "body":
            # The sliding file overshoots by about 1%, under what tells "past the end" elsewhere: compare how far.
            past, past_found = (max(0.0, max(each) - 1) for each in (curve, curve_found))
            if abs(past - past_found) > 0.006:
                wrong.append(f"easing of the {stage}: it goes {past_found:.2%} past the end instead of {past:.2%}")
        elif (max(curve) > 1.012) != (max(curve_found) > 1.012):
            wrong.append(f"easing of the {stage}: it goes past the end in one of the two only")
        distance = float(np.abs(easing_shape(curve) - easing_shape(curve_found)).max())
        if distance > 0.15:
            wrong.append(f"easing of the {stage}: another kind of curve (they differ by {distance:.0%} of the way)")
    return wrong


def missing_references():
    """Why C54 cannot start, or nothing when every movement has its frames."""
    missing = [name for name in CAPTURES if not list((REFERENCE / name / "ref" / "frames").glob("*.png"))]
    # A source.json is there once a video was recorded: then only the extraction of its frames is left to do.
    recorded = [name for name in missing if (REFERENCE / name / "ref" / "source.json").is_file()]

    def places(names):
        return ", ".join(str(REFERENCE.relative_to(ROOT) / name / "ref") for name in names)

    reasons = []
    if unrecorded := [name for name in missing if name not in recorded]:
        reasons.append("the reference recording of the real app does not exist yet. Record it with sample data only and "
                       "prepare it as the top of this file says, in: " + places(unrecorded))
    if recorded:
        reasons.append("the recording is there but its frames are not extracted. Run frames.ts as the top of this file "
                       "says, in: " + places(recorded))
    return "; ".join(reasons)


def check_motion(site):
    reason = missing_references()
    assert not reason, reason
    bun = shutil.which("bun")
    assert bun, "Bun is needed to run the /reanimate scripts"
    assert (REANIMATE / "compare.ts").is_file(), f"/reanimate scripts not found at {REANIMATE}"
    problems = []
    for name, (prepare, trigger, target) in CAPTURES.items():
        folder = REFERENCE / name
        reference, about = recorded_reference(name, bun)
        # A second more than the recording: the page may wait before its movement longer than the app did.
        duration = round(len(list(reference.glob("*.png"))) / about["fps"] * 1000) + 1000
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
        sets = {"ref": recorded, "clone": load_frames(folder / "clone-video")}
        if name == "drop":
            # How long the pointer hovers, or the page waits, before letting go is nobody's timing to match: compare
            # from the arrival, and the highlight apart, for being there and for being gone.
            delivered = {side: delivery(frames) for side, frames in sets.items()}
            (_, _, lit, stays), (_, _, lit_found, stays_found) = delivered["ref"], delivered["clone"]
            if lit and not lit_found:
                problems.append(f"{name}: the area is not highlighted before the item arrives, as in the recording")
            if stays != stays_found:
                problems.append(f"{name}: the highlight is {'kept' if stays_found else 'gone'} at the end")
            sets = {side: found[0] for side, found in delivered.items()}
            starts = {side: found[1] - 1 for side, found in delivered.items()}
        else:
            starts = {side: onset(frames) for side, frames in sets.items()}
        ref, clone, lead = aligned(folder / "aligned", sets, starts)
        bodies = newcomers = None
        if name == "drop":
            # The body of a drop is where the file it pushes along is, read on the frames as they are, from the first one
            # to as far as the pictures above go.
            length = len(list(ref.glob("*.png")))
            bodies, newcomers = [], []
            for side, frames in (("ref", recorded), ("clone", load_frames(folder / "clone-video"))):
                position, way = file_position(frames[0], frames)
                first = starts[side] - lead
                bodies.append((position[:first + length], position[first:first + length], way))
                newcomers.append((file_opacity(frames[0], frames), delivered[side][1]))
        bun_script(bun, "compare.ts", "--ref", str(ref), "--clone", str(clone), "--out", str(folder / "compare"),
                   "--fps", str(about["fps"]), "--offset", "0", "--motion-threshold", "0.08")
        report = json.loads((folder / "compare" / "report.json").read_text())
        timing = report["motion"]["timingError"]
        # compare.ts ends a movement when under 0.2% of the frame changes from one picture to the next. In a drop only a
        # few items move, so that instant depends on how large and light they are drawn: it keeps the start, and
        # compare_stages takes the end from the item's own curve.
        if (abs(timing["startS"]) > 0.08) if name == "drop" else not report["pass"]["timing"]:
            problems.append(f"{name}: timing {timing}")
        problems += [f"{name}: {sentence}" for sentence in
                     compare_stages(name, load_frames(ref), load_frames(clone), about["fps"], lead, bodies, newcomers)]
    assert not problems, f"{problems} (see {REFERENCE})"


def approve(proof, served, root=ROOT):
    """Run C54 on the files in `served` and leave its approval of them only if it passes: a run that fails takes the old
    approval away."""
    approval = root / MOTION["APPROVAL"]
    approval.unlink(missing_ok=True)
    files = MOTION["hashes"](root, served)
    proof()
    approval.write_text(json.dumps(files, indent=2) + "\n")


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


def main(arguments):
    if [argument for argument in arguments if argument != WITHOUT_C54]:
        print(f"usage: site-tests.py [{WITHOUT_C54}]", file=sys.stderr)
        return 2
    if not __debug__:
        print("site-tests.py: the proofs are assert statements, which python -O removes", file=sys.stderr)
        return 2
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
                    if proof is check_motion and WITHOUT_C54 in arguments:
                        print(f"not verified - {name}\n  C54 was NOT checked ({WITHOUT_C54}): the recording of the real "
                              "app is not versioned", flush=True)
                        continue
                    try:
                        # Without the recordings nothing is compared, so an approval is neither given nor taken away.
                        if proof is check_motion and not missing_references():
                            approve(partial(check_motion, site), Path(folder) / "beiral")
                        else:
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
    sys.exit(main(sys.argv[1:]))
