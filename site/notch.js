// The demonstration notch. It moves with the app's own values and reads no file of the visitor.
(() => {
  // Every duration, delay and curve on the page. A "file:line" is where the app sets the value, under
  // Sources/Beiral; springs are SwiftUI's (response in seconds, damping fraction).
  const TIMING = {
    open: {response: 0.42, damping: 0.78},                    // Notch/NotchModel.swift:342
    close: {response: 0.38, damping: 0.95},                   // Notch/NotchModel.swift:345
    area: {response: 0.3, damping: 0.8},                      // Notch/OpenNotchView.swift:140
    widget: {response: 0.3, damping: 0.8},                    // Widgets/WidgetsView.swift:77
    drop: {response: 0.35, damping: 0.8},                     // Tray/TrayStore.swift:224
    contentIn: {ms: 220, delay: 60, ease: "ease-out", scale: 0.92}, // Notch/NotchRootView.swift:41-42
    contentOut: {ms: 100, ease: "ease-in"},                   // Notch/NotchRootView.swift:43
    closedContent: {ms: 150, ease: "ease-in-out"},            // Notch/NotchRootView.swift:47
    target: {ms: 150, ease: "ease-out"},                      // Tray/TrayView.swift:34
    openDelay: 0,                                             // Settings/Preferences.swift:510
    closeDelay: 180,                                          // Settings/Preferences.swift:511
    // Choices of the page, with no counterpart in the app:
    hold: 300,      // how long the Shelf stays highlighted before "Drop a file" lands
    copied: 1800,   // how long the copy button says it copied
  };
  // Sizes live in style.css: open height 232 (Settings/Appearance.swift:99), closed 190 wide on a screen without a
  // notch (Notch/NotchGeometry.swift:66) plus a 44 tab on each side (Notch/NotchModel.swift:272), radii from
  // Notch/NotchRootView.swift:30-31.
  // Every area has one width: with the menu "In the notch", no area is narrower than the menu needs
  // (Nook/NookLayout.swift:106-108), and four names need more than any of these areas asks for.
  const SHELF_LIMIT = 8; // a choice of the page: the app keeps every file

  const root = document.documentElement;
  const notch = document.querySelector("#notch");
  const opener = notch.querySelector("[data-opens-notch]");
  const tabs = [...notch.querySelectorAll('[role="tab"]')];
  const zone = notch.querySelector(".zone");
  const shelf = document.querySelector("#shelf");
  const demo = document.querySelector("#demo-file");
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");

  // SwiftUI's spring, sampled into a CSS linear() easing that runs until it settles within 0.1%.
  function spring({response, damping}) {
    const natural = 2 * Math.PI / response;
    const damped = natural * Math.sqrt(1 - damping ** 2);
    const seconds = -Math.log(0.001 * Math.sqrt(1 - damping ** 2)) / (damping * natural);
    const steps = Math.ceil(seconds * 60);
    const points = Array.from({length: steps}, (_, step) => {
      const t = seconds * step / steps;
      const wave = Math.cos(damped * t) + damping * natural / damped * Math.sin(damped * t);
      return +(1 - Math.exp(-damping * natural * t) * wave).toFixed(4);
    });
    const easing = `linear(${[...points, 1].join(",")})`;
    return {ms: Math.round(seconds * 1000), ease: CSS.supports("animation-timing-function", easing) ? easing : "ease-out"};
  }

  const springs = {open: spring(TIMING.open), close: spring(TIMING.close), area: spring(TIMING.area),
    widget: spring(TIMING.widget), drop: spring(TIMING.drop)};
  const variables = {
    "open-ms": `${springs.open.ms}ms`, "open-ease": springs.open.ease,
    "close-ms": `${springs.close.ms}ms`, "close-ease": springs.close.ease,
    "area-ms": `${springs.area.ms}ms`, "area-ease": springs.area.ease,
    "in-ms": `${TIMING.contentIn.ms}ms`, "in-delay": `${TIMING.contentIn.delay}ms`, "in-ease": TIMING.contentIn.ease,
    "in-scale": TIMING.contentIn.scale,
    "out-ms": `${TIMING.contentOut.ms}ms`, "out-ease": TIMING.contentOut.ease,
    "closed-ms": `${TIMING.closedContent.ms}ms`, "closed-ease": TIMING.closedContent.ease,
    "target-ms": `${TIMING.target.ms}ms`, "target-ease": TIMING.target.ease,
  };
  for (const [name, value] of Object.entries(variables)) root.style.setProperty(`--${name}`, value);

  const mark = document.querySelector(".tab-mark");
  const selected = () => tabs.find(tab => tab.getAttribute("aria-selected") === "true");
  const isOpen = () => notch.dataset.state === "open";

  // Mouse state, as in Notch/NotchManager.swift: the pointer closes the notch when it leaves, unless the notch was
  // opened some other way and the pointer has not reached it yet (`held`).
  let held = true;
  let blocked = false;       // closed under the pointer: wait for it to leave before opening again
  let openTimer = 0;
  let closeTimer = 0;
  let pointer = {x: -1, y: -1};

  const contains = (box, x, y, marginX = 0, marginY = 0) =>
    x >= box.left - marginX && x <= box.right + marginX && y >= box.top - marginY && y <= box.bottom + marginY;
  // Margins of the hover areas: Notch/NotchManager.swift:560 (closed) and 608 (open).
  const over = (x, y) => contains(notch.getBoundingClientRect(), x, y, isOpen() ? 12 : 6, isOpen() ? 14 : 0);

  function stopTimers() {
    clearTimeout(openTimer);
    clearTimeout(closeTimer);
    openTimer = closeTimer = 0;
  }

  function open() {
    stopTimers();
    notch.dataset.state = "open";
  }

  function close() {
    stopTimers();
    if (!isOpen()) return;
    const focused = notch.contains(document.activeElement);
    blocked = over(pointer.x, pointer.y);
    notch.dataset.state = "closed";
    if (focused) opener.focus({preventScroll: true});
  }

  function select(tab) {
    if (tab === selected()) return;
    const from = mark.getBoundingClientRect();
    for (const other of tabs) {
      other.setAttribute("aria-selected", other === tab);
      other.tabIndex = other === tab ? 0 : -1;
      document.getElementById(other.getAttribute("aria-controls")).classList.toggle("selected", other === tab);
    }
    tab.prepend(mark);
    const to = mark.getBoundingClientRect();
    if (!reduced.matches && from.width && to.width) {
      mark.animate([{transform: `translateX(${from.x - to.x}px) scaleX(${from.width / to.width})`}, {transform: "none"}],
        {duration: springs.area.ms, easing: springs.area.ease});
    }
  }

  const shelfTab = document.querySelector("#tab-shelf");
  // The number beside "Shelf" in the menu (Notch/OpenNotchView.swift).
  const count = () => { shelfTab.dataset.was = shelfTab.dataset.count; shelfTab.dataset.count = shelf.children.length; };

  // The Widgets area shows one widget at a time, chosen on its rail.
  const rail = [...notch.querySelectorAll(".rail button")];
  function show(choice) {
    if (choice.getAttribute("aria-pressed") === "true") return;
    for (const button of rail) button.setAttribute("aria-pressed", button === choice);
    for (const view of notch.querySelectorAll("[data-widget]")) {
      view.hidden = view.dataset.widget !== choice.value;
      if (!view.hidden) view.animate([{opacity: 0}, {opacity: 1}], {duration: springs.widget.ms, easing: springs.widget.ease});
    }
  }

  // Add a copy of the demo file to the Shelf, newest first, with the next free name as the app gives it.
  function receive() {
    const taken = new Set([...shelf.querySelectorAll("span")].map(span => span.dataset.en ?? span.textContent));
    let number = 1;
    while (taken.has(number === 1 ? "Invoice.pdf" : `Invoice ${number}.pdf`)) number += 1;
    const suffix = number === 1 ? "" : ` ${number}`;
    const item = document.createElement("li");
    item.innerHTML = '<svg class="file paper" aria-hidden="true"><use href="#i-doc"/></svg><span></span>';
    const name = item.querySelector("span");
    name.dataset.en = `Invoice${suffix}.pdf`;
    name.dataset.pt = `Recibo${suffix}.pdf`;
    name.textContent = root.lang === "en" ? name.dataset.en : name.dataset.pt;

    if (shelf.children.length >= SHELF_LIMIT) shelf.lastElementChild.remove();
    const before = [...shelf.children].map(child => [child, child.getBoundingClientRect()]);
    shelf.prepend(item);
    shelf.scrollLeft = 0;
    count();
    const timing = {duration: springs.drop.ms, easing: springs.drop.ease};
    item.animate([{opacity: 0}, {opacity: 1}], timing);
    // The app animates the count with the files (Tray/TrayStore.swift:224): the old number fades into the new one.
    shelfTab.animate([{color: "#fff"}, {color: "transparent"}], {...timing, pseudoElement: "::before"});
    shelfTab.animate([{color: "transparent"}, {color: "#fff"}], {...timing, pseudoElement: "::after"});
    if (reduced.matches) return;
    for (const [child, old] of before) {
      const now = child.getBoundingClientRect();
      if (old.width) child.animate([{transform: `translate(${old.x - now.x}px, ${old.y - now.y}px)`}, {transform: "none"}], timing);
    }
  }

  let cleared = 0; // how many times the Shelf was cleared

  // "Drop a file": show the Shelf, highlight it as a drag would, then keep the file.
  function drop() {
    held = true;
    open();
    select(shelfTab);
    zone.classList.add("targeted");
    const asked = cleared;
    zone.animate([{opacity: 1}, {opacity: 1}], TIMING.hold).finished.then(() => {
      if (asked !== cleared) return; // clearing the Shelf also gave up what was on its way there
      zone.classList.remove("targeted");
      receive();
    });
  }

  function hover(x, y) {
    pointer = {x, y};
    if (!isOpen()) {
      if (!over(x, y)) {
        blocked = false;
        clearTimeout(openTimer);
        openTimer = 0;
      } else if (!blocked && !openTimer) {
        openTimer = setTimeout(() => { held = false; open(); }, TIMING.openDelay);
      }
      return;
    }
    const inside = over(x, y);
    if (inside) held = false;
    if (inside || held) {
      clearTimeout(closeTimer);
      closeTimer = 0;
    } else if (!closeTimer) {
      closeTimer = setTimeout(close, TIMING.closeDelay);
    }
  }

  let ghost = null; // the copy that follows the pointer
  let dragger = null; // the pointer that drags it: one drag at a time
  document.addEventListener("pointermove", event => {
    if (event.pointerType === "mouse" && !ghost) hover(event.clientX, event.clientY);
  });
  root.addEventListener("pointerleave", event => {
    if (event.pointerType === "mouse" && !ghost) hover(-1, -1);
  });

  // Dragging the demo file: reaching the closed notch opens the Shelf; letting go over the notch keeps the file.
  function dragTo(x, y) {
    pointer = {x, y};
    ghost.style.left = `${x}px`;
    ghost.style.top = `${y}px`;
    const inside = over(x, y);
    if (inside) {
      stopTimers();
      if (!isOpen()) {
        held = false;
        open();
        select(shelfTab);
      }
    } else if (isOpen() && !held && !closeTimer) {
      closeTimer = setTimeout(close, TIMING.closeDelay);
    }
    zone.classList.toggle("targeted", inside && selected() === shelfTab);
  }

  function endDrag(keep) {
    if (!ghost) return;
    ghost.remove();
    ghost = dragger = null;
    zone.classList.remove("targeted");
    if (!keep || !isOpen() || !over(pointer.x, pointer.y)) return;
    select(shelfTab);
    receive();
  }

  demo.addEventListener("pointerdown", event => {
    if (event.button !== 0 || ghost) return;
    event.preventDefault();
    dragger = event.pointerId;
    demo.setPointerCapture(event.pointerId);
    ghost = demo.cloneNode(true);
    ghost.classList.add("ghost");
    ghost.setAttribute("aria-hidden", "true");
    document.body.append(ghost);
    dragTo(event.clientX, event.clientY);
  });
  const dragging = event => ghost && event.pointerId === dragger;
  demo.addEventListener("pointermove", event => dragging(event) && dragTo(event.clientX, event.clientY));
  demo.addEventListener("pointerup", event => {
    if (!dragging(event)) return;
    dragTo(event.clientX, event.clientY); // the release may be the first word of where the pointer is
    endDrag(true);
  });
  for (const type of ["pointercancel", "lostpointercapture"]) {
    demo.addEventListener(type, event => dragging(event) && endDrag(false));
  }

  // A file dragged in from the visitor's computer is refused, so the browser does not open it either.
  for (const type of ["dragenter", "dragover", "drop"]) {
    document.addEventListener(type, event => {
      if (event.dataTransfer?.types.includes("Files")) {
        event.preventDefault();
        event.dataTransfer.dropEffect = "none";
      }
    });
  }

  // `detail` is 0 when a button is activated from the keyboard.
  opener.addEventListener("click", event => {
    open();
    if (event.detail === 0) {
      held = true;
      selected().focus({preventScroll: true});
    }
  });
  for (const tab of tabs) {
    tab.addEventListener("click", () => select(tab));
    tab.addEventListener("keydown", event => {
      const step = {ArrowRight: 1, ArrowLeft: -1}[event.key];
      const index = event.key === "Home" ? 0 : event.key === "End" ? tabs.length - 1
        : step ? (tabs.indexOf(tab) + step + tabs.length) % tabs.length : null;
      if (index === null) return;
      event.preventDefault();
      select(tabs[index]);
      tabs[index].focus({preventScroll: true});
    });
  }
  // Once the keyboard is in charge, a close that the pointer scheduled would take the focus away: cancel it, and leave
  // the notch open until the pointer comes back. A click with no `detail` is an activation without a pointer.
  function keyboardTakes() {
    if (!isOpen() || over(pointer.x, pointer.y)) return;
    held = true;
    clearTimeout(closeTimer);
    closeTimer = 0;
  }
  notch.addEventListener("keydown", event => event.key !== "Escape" && keyboardTakes());
  notch.addEventListener("focusin", event => event.target.matches(":focus-visible") && keyboardTakes());
  notch.addEventListener("click", event => event.detail === 0 && keyboardTakes());

  document.querySelector("#drop-button").addEventListener("click", drop);
  notch.querySelector(".clear").addEventListener("click", () => {
    cleared += 1;
    zone.classList.remove("targeted");
    shelf.replaceChildren();
    count();
  });
  for (const button of rail) button.addEventListener("click", () => show(button));
  // The button is named after what a press does, in both languages (language.js swaps the two).
  notch.querySelector(".play").addEventListener("click", event => {
    const button = event.currentTarget;
    const playing = button.dataset.playing !== "true";
    button.dataset.playing = playing;
    button.setAttribute("data-en-aria-label", playing ? "Pause" : "Play");
    button.setAttribute("data-pt-aria-label", playing ? "Pausar" : "Tocar");
    button.setAttribute("aria-label", button.getAttribute(root.lang === "en" ? "data-en-aria-label" : "data-pt-aria-label"));
  });
  document.addEventListener("keydown", event => {
    if (event.key === "Escape") close();
  });
  document.addEventListener("click", event => {
    if (!event.target.closest("#notch, [data-notch-control]")) close();
  });

  const copy = document.querySelector("#copy");
  const command = document.querySelector(".command code");
  let copyTimer = 0;
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(command.textContent);
    } catch {
      getSelection().selectAllChildren(command);
      return;
    }
    copy.textContent = root.lang === "en" ? "Copied" : "Copiado";
    clearTimeout(copyTimer);
    copyTimer = setTimeout(() => { copy.textContent = root.lang === "en" ? "Copy" : "Copiar"; }, TIMING.copied);
  });

  // The demonstration opens on Home, as the app does. Without scripts the Shelf is what stays on
  // screen: nothing can be pressed there, and it shows what the notch keeps.
  select(tabs[0]);
  root.classList.add("js");
})();
