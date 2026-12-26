// English is written in the HTML; Portuguese sits beside it in data-pt and data-pt-<attribute>.
(() => {
  const KEY = "beiral-language";
  const ATTRIBUTES = ["aria-label", "content", "href"];
  const root = document.documentElement;
  const buttons = document.querySelectorAll(".language button");
  const known = value => value === "en" || value === "pt";

  function saved() {
    try {
      return localStorage.getItem(KEY);
    } catch {
      return null; // Storage can be blocked: the switch still works for this visit.
    }
  }

  // ?lang=, then the saved choice, then the first English or Portuguese of the browser, then English.
  function initial() {
    const query = new URLSearchParams(location.search).get("lang");
    if (known(query)) return query;
    if (known(saved())) return saved();
    const preferred = (navigator.languages || []).map(tag => tag.toLowerCase().split("-")[0]).find(known);
    return preferred || "en";
  }

  function show(language) {
    const portuguese = language === "pt";
    root.lang = portuguese ? "pt-BR" : "en";
    for (const element of document.querySelectorAll("[data-pt]")) {
      element.dataset.en ??= element.textContent;
      element.textContent = portuguese ? element.dataset.pt : element.dataset.en;
    }
    for (const name of ATTRIBUTES) {
      for (const element of document.querySelectorAll(`[data-pt-${name}]`)) {
        if (!element.hasAttribute(`data-en-${name}`)) element.setAttribute(`data-en-${name}`, element.getAttribute(name));
        element.setAttribute(name, element.getAttribute(`data-${portuguese ? "pt" : "en"}-${name}`));
      }
    }
    for (const button of buttons) button.setAttribute("aria-pressed", button.value === language);
    // The link to the top of the page keeps the language, also over a saved choice or ?lang=.
    for (const link of document.querySelectorAll("a.brand")) link.setAttribute("href", `./?lang=${language}`);
  }

  show(initial());

  for (const button of buttons) {
    button.addEventListener("click", () => {
      const position = scrollY;
      // Keep the position even when the other language needs fewer lines.
      document.body.style.minHeight = `${position + innerHeight}px`;
      show(button.value);
      scrollTo({top: position, behavior: "instant"});
      try {
        localStorage.setItem(KEY, button.value);
      } catch {
        // Not remembered when storage is blocked.
      }
      const address = new URL(location.href);
      if (address.searchParams.has("lang")) {
        address.searchParams.set("lang", button.value);
        history.replaceState(null, "", address);
      }
    });
  }

  addEventListener("resize", () => document.body.style.removeProperty("min-height"));
})();
