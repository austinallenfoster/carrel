// Haint Blue's look for Google Docs and Word (and their sign-in pages), asked of the panel
// service every two seconds through the add-on's background part:
//   paper  (the default) grayscale, like e-ink, except whatever the app colors blue (links,
//          selections, its blue buttons), which comes out in Haint Blue; the screen also
//          goes warm (carrel-paper)
//   color  as the app comes
// The look is a color filter over the page (and Word's editor frame), so nothing inside the
// app has to be restyled. ("haint", the old default, is the paper look now.)
// Focus mode: just the page, on a quiet gray desk. In Google Docs that's Docs' own minimal
// editor (see docsGo); in Word the app's menus, toolbars and side panels are hidden. A small
// ghost button at the bottom right brings them back. It only hides what it finds; if the
// writing area would end up hidden, it leaves the app as it is.
// Nothing here is built from HTML text: Google's signed-in pages only accept elements made
// one by one (their Trusted Types rule), and one string of HTML stopped the whole add-on.
(() => {
  if (window.__haintLook) return;            // injected twice (install, then page load)
  window.__haintLook = true;
  const TOP = window.top === window;
  const HOST = window.__haintHost || location.host;       // (__haint*: tests/look-test.sh)
  const PATH = window.__haintPath || location.pathname;
  const DOCS = HOST === "docs.google.com" && /^\/document\/(u\/\d+\/)?d\//.test(PATH);
  // Docs' home page (the list of documents): the ghost is there too, as on Word's home page;
  // it sets whether documents open in focus mode (for this tab, as on a document's page).
  const DOCS_HOME = HOST === "docs.google.com" && /^\/document\/(u\/\d+\/)?$/.test(PATH);
  const WORD_TOP = HOST === "word.cloud.microsoft" || HOST === "onedrive.live.com" || HOST.endsWith(".sharepoint.com");
  const WORD_FRAME = HOST.endsWith(".officeapps.live.com");
  const INK = "#1d1c1a", HAINT = "#7fb6bb", DESK = "#e3e0da";
  const GHOST = "M86 5 C108 5 123 21 122 44 C121 58 119 67 121 79 C125 101 131 124 137 146 C141 161 144 173 147 183 C139 177 131 177 125 185 C117 175 105 175 97 187 C89 177 75 177 65 189 C55 181 41 181 27 189 C19 185 11 185 3 191 C17 172 31 150 41 122 C49 100 53 84 54 71 C55 61 53 54 53 44 C53 21 66 5 86 5 Z";
  const SVGNS = "http://www.w3.org/2000/svg";

  // What focus mode hides, per app. Anything not on the page is simply skipped. On top of
  // these, whatever sits wholly above (or below) the writing area is put away too, so a
  // renamed toolbar doesn't bring focus mode down.
  const FOCUS_HIDE = DOCS ? [
    "#docs-chrome",                                   // title, menus and toolbar
    ".left-sidebar-container", ".navigation-widget", ".navigation-widget-hat",  // outline, tabs
    "#docs-side-toolbar", ".companion-app-switcher-container", "#docs-companion-app-switcher",
    ".docs-companion-app-switcher-container", ".docs-explore-widget", "#docs-explore-widget",
    "#kix-horizontal-ruler", ".kix-horizontal-ruler-container", ".kix-vertical-ruler",
    ".docs-instant-button-bubble", ".docs-instant-docos-entrypoint", "#docs-instant-button-bubble",
  ] : WORD_TOP ? [
    "#O365_NavHeader", "#officeHeader", "#HeaderContainer", "[data-automation-id='officeHeader']",
  ] : WORD_FRAME ? [
    "#RibbonContainer", "#Ribbon", "#ribbon", ".ms-Ribbon", "[data-automation-id='Ribbon']",
    "#SimplifiedRibbonContainer", "#Fluent-Ribbon", "#AppHeaderPanel", "#StatusBarContainer",
    "#WACRibbonPanel", "#HeaderTopBars", "#WACStatusBarContainer",
  ] : [];
  // The writing area that must stay visible (in Word's outer page: the frame Word is in).
  const WRITING = DOCS ? "#docs-editor"
    : WORD_FRAME ? "#WACViewPanel, #PageContentContainer, #WACViewPanel_EditingElement, [role='document']"
    : WORD_TOP ? "iframe" : null;
  const FOCUS_APP = DOCS || WORD_TOP || WORD_FRAME;

  // The paper filter: brightness becomes a gray ramp, ink to white; how blue a color is
  // decides how much of a second ramp, deep to pale Haint Blue, shows through instead.
  // (Its area is fixed and large, not the page's box: some pages, Word's, are only as tall as
  // their header, with the app in a frame that hangs below it.)
  function svgEl(tag, attrs, parent) {
    const e = document.createElementNS(SVGNS, tag);
    for (const k in attrs) e.setAttribute(k, attrs[k]);
    if (parent) parent.appendChild(e);
    return e;
  }
  const filters = svgEl("svg", { "aria-hidden": "true", style: "position:absolute;width:0;height:0;overflow:hidden" });
  const flt = svgEl("filter", { id: "haint-paper", "color-interpolation-filters": "sRGB", filterUnits: "userSpaceOnUse",
                                x: "-100", y: "-100", width: "8000", height: "6000" }, filters);
  svgEl("feColorMatrix", { in: "SourceGraphic", type: "matrix", result: "gray", values:
    "0.1959 0.6591 0.0665 0 0.0784  0.1959 0.6591 0.0665 0 0.0784  0.1959 0.6591 0.0665 0 0.0784  0 0 0 1 0" }, flt);
  svgEl("feColorMatrix", { in: "SourceGraphic", type: "matrix", result: "blue", values:
    "0.1351 0.4544 0.0459 0 0.0745  0.1251 0.4207 0.0425 0 0.2902  0.1167 0.3927 0.0396 0 0.3686  -2 -2 4 0 0" }, flt);
  svgEl("feComposite", { in: "blue", in2: "gray", operator: "over", result: "both" }, flt);
  svgEl("feComposite", { in: "both", in2: "SourceGraphic", operator: "in" }, flt);

  const lookStyle = document.createElement("style");
  const LOOKS = { paper: "url(#haint-paper)" };
  // Where the filter goes. A page that holds the app in a big frame (Word, both its outer
  // page and the Office page around the editor) can't color that frame through its own
  // filter (the frame is laid out outside it), so the page filters everything but the frame,
  // and the frame filters itself. Any other page: the whole page at once.
  function bigFrame() {
    for (const f of document.querySelectorAll("iframe")) {
      const r = f.getBoundingClientRect();
      if (r.width > 300 && r.height > 300) return true;
    }
    return false;
  }
  function lookCss(look) {
    const v = LOOKS[look];
    if (!v) return "";
    return bigFrame() ? `body > :not(iframe):not(:has(iframe)) { filter: ${v} !important; }`
                      : `html { filter: ${v} !important; }`;
  }
  const accentStyle = document.createElement("style");
  accentStyle.textContent = `::selection { background: rgba(127, 182, 187, 0.45); }`;

  const focusStyle = document.createElement("style");
  focusStyle.textContent = (FOCUS_HIDE.length ? FOCUS_HIDE.join(",\n") + " { display: none !important; }\n" : "") + `
    .haint-focus-away { display: none !important; }
    ${DOCS ? `html, body, .kix-appview-editor, #docs-editor, #docs-editor-container { background: ${DESK} !important; }
              /* the page fills the screen once the menus are gone (Docs sized it for less) */
              #docs-editor, .kix-appview-editor { height: 100vh !important; }
              .kix-appview-editor { padding-top: 28px !important; box-sizing: border-box; }` : ""}
    ${WORD_FRAME ? `/* Word places its parts by fixed offsets: close the gaps the bars leave */
              #application, #WACAppBase, #WACContainer { top: 0 !important; bottom: 0 !important; height: auto !important; }
              #WACScroller, #WACContainer, #WACAppBase, #application { background: ${DESK} !important; }` : ""}`;

  // The ghost button: toolbar back, toolbar away. It lives in the page's top layer, so the
  // look's filter doesn't gray it out.
  let button = null, label = null;
  function makeButton() {
    button = document.createElement("button");
    button.type = "button";
    button.className = "haint-ghost";
    if ("popover" in button) button.setAttribute("popover", "manual");
    button.style.cssText = `position:fixed;inset:auto 18px 18px auto;width:40px;height:40px;border-radius:20px;
      border:1px solid rgba(255,255,255,.12);padding:0;margin:0;background:${INK};cursor:pointer;opacity:.55;
      display:flex;align-items:center;justify-content:center;box-shadow:0 2px 10px rgba(0,0,0,.18);
      transition:opacity .2s;z-index:2147483647;overflow:visible;color-scheme:normal;`;
    const svg = document.createElementNS(SVGNS, "svg");
    svg.setAttribute("width", "18"); svg.setAttribute("height", "23"); svg.setAttribute("viewBox", "0 0 150 194");
    svg.setAttribute("aria-hidden", "true");
    const path = document.createElementNS(SVGNS, "path");
    path.setAttribute("fill", HAINT); path.setAttribute("d", GHOST);
    svg.appendChild(path); button.appendChild(svg);
    // A small label to its left on hover, so people know what the ghost does: "Focus mode"
    // or "Exit focus mode". Drawn by the page rather than as a browser tooltip, which is slow
    // to appear and easy to miss.
    label = document.createElement("span");
    label.className = "haint-ghost-label";
    label.setAttribute("aria-hidden", "true");
    label.style.cssText = `position:absolute;right:50px;top:50%;transform:translate(4px,-50%);
      padding:6px 10px;border-radius:7px;background:${INK};color:#f4f1ea;border:1px solid rgba(255,255,255,.12);
      font:500 12.5px/1.2 system-ui,"DejaVu Sans",sans-serif;letter-spacing:normal;text-transform:none;
      white-space:nowrap;pointer-events:none;opacity:0;transition:opacity .15s,transform .15s;
      box-shadow:0 2px 10px rgba(0,0,0,.18);`;
    button.appendChild(label);
    const hover = (on) => {
      button.style.opacity = on ? "1" : ".55";
      label.style.opacity = on ? "1" : "0";
      label.style.transform = on ? "translate(0,-50%)" : "translate(4px,-50%)";
    };
    button.addEventListener("mouseenter", () => hover(true));
    button.addEventListener("mouseleave", () => hover(false));
    button.addEventListener("focus", () => hover(true));
    button.addEventListener("blur", () => hover(false));
    button.addEventListener("click", (e) => {
      e.preventDefault(); e.stopPropagation();
      toolbarShown = !toolbarShown;              // at once; the background part remembers it
      if (DOCS || DOCS_HOME) { try { sessionStorage.setItem("haintToolbar", toolbarShown ? "1" : ""); } catch (err) { /* */ } }
      apply(Object.assign({}, last, { toolbar: toolbarShown }));
      send({ q: "toolbar", show: toolbarShown });
    });
  }
  function showButton(on) {
    if (on && !button.isConnected) {
      document.documentElement.appendChild(button);
      try { button.showPopover && button.showPopover(); } catch (e) { /* plain fixed button */ }
    }
    if (!on && button.isConnected) button.remove();
  }

  const root = () => document.head || document.documentElement;
  const put = (el, on, where) => {
    if (on && !el.isConnected) (where || root()).appendChild(el);
    if (!on && el.isConnected) el.remove();
  };

  function writingEl() {
    if (!WRITING) return null;
    if (WORD_TOP) {   // the biggest frame on the page
      let best = null, area = 0;
      for (const f of document.querySelectorAll("iframe")) {
        const r = f.getBoundingClientRect();
        if (r.width * r.height > area) { area = r.width * r.height; best = f; }
      }
      return area > 200 * 200 ? best : null;
    }
    const w = document.querySelector(WRITING);
    if (w || !WORD_FRAME || !document.body) return w;
    // Word's own page, laid out differently than expected: the biggest box at the middle of
    // the screen that still fits on it.
    let e = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    if (!e || e === document.body || e === document.documentElement) return null;
    while (e.parentElement && e.parentElement !== document.body) {
      const r = e.parentElement.getBoundingClientRect();
      if (r.height > innerHeight + 2 || r.width > innerWidth + 2 || r.top < -2) break;
      if (document.querySelector(FOCUS_HIDE.join(",")) && e.parentElement.contains(document.querySelector(FOCUS_HIDE.join(",")))) break;
      e = e.parentElement;
    }
    const r = e.getBoundingClientRect();
    return r.height > 200 && r.width > 200 ? e : null;
  }
  function writingVisible() {
    if (!WRITING) return true;
    const w = writingEl();
    if (!w) return false;
    const r = w.getBoundingClientRect();
    return r.height > 150 && r.width > 150;
  }
  // Put away the bars that sit wholly above or below the writing area: at each level from
  // the writing area up, its neighbors that are short and entirely outside its top or bottom.
  function putAwayBars() {
    const w = writingEl();
    if (!w) return;
    const wr = w.getBoundingClientRect();
    for (let n = w; n && n.parentElement && n !== document.body && n !== document.documentElement; n = n.parentElement) {
      for (const s of n.parentElement.children) {
        if (s === n || s === button || /^(SCRIPT|STYLE|LINK|svg)$/i.test(s.tagName) || s.classList.contains("haint-focus-away")) continue;
        const r = s.getBoundingClientRect();
        if (r.height <= 0 || r.width <= 0 || r.height > 220) continue;
        if (r.bottom <= wr.top + 2 || (r.top >= wr.bottom - 2 && r.height < 80)) s.classList.add("haint-focus-away");
      }
    }
  }
  function bringBackBars() {
    for (const e of document.querySelectorAll(".haint-focus-away")) e.classList.remove("haint-focus-away");
  }

  // Google Docs has a focused editor of its own: the document's /view?rm=minimal address,
  // no title, menus or toolbar, still fully editable. Focus mode opens documents that way,
  // and the ghost button reopens the document's usual /edit page (for this tab, until the
  // button is pressed again). If Docs ever refuses the address, focus mode stays off for the
  // tab instead of going round in circles.
  const DOCS_PAGE = DOCS && TOP && /\/(edit|view)$/.test(PATH);
  function docsMinimal() { return /\/view$/.test(PATH) && new URLSearchParams(location.search).get("rm") === "minimal"; }
  function docsGo(minimal) {
    const u = new URL(location.href);
    if (minimal) { u.pathname = u.pathname.replace(/\/edit$/, "/view"); u.searchParams.set("rm", "minimal"); }
    else { u.pathname = u.pathname.replace(/\/view$/, "/edit"); u.searchParams.delete("rm"); }
    if (u.href === location.href) return;
    try {
      const now = Date.now(), t = JSON.parse(sessionStorage.getItem("haintHops") || "[]").filter((x) => now - x < 30000);
      if (t.length >= 3) { broken = true; return; }
      sessionStorage.setItem("haintHops", JSON.stringify(t.concat(now)));
    } catch (err) { /* no storage: go anyway */ }
    location.replace(u.href);
  }
  function docsToolbarWanted() {
    try { return sessionStorage.getItem("haintToolbar") === "1"; } catch (err) { return false; }
  }

  let toolbarShown = false, focusOn = false, broken = false, last = {};
  function apply(s) {
    last = s;
    if (DOCS_HOME) toolbarShown = docsToolbarWanted();
    if (DOCS_PAGE && !broken) {
      toolbarShown = docsToolbarWanted();
      const minimal = !!s.focus && !toolbarShown;
      // (A plain /view page, someone's read-only link, is left alone when focus is off.)
      const onEdit = /\/edit$/.test(PATH);
      if (minimal && onEdit) { docsGo(true); if (!broken) return; }
      if (!minimal && docsMinimal()) { docsGo(false); if (!broken) return; }
    }
    const look = s.look === "color" ? "color" : "paper";
    if (TOP || WORD_FRAME) {
      put(filters, look === "paper", document.documentElement);
      const css = lookCss(look);
      if (lookStyle.textContent !== css) lookStyle.textContent = css;
      put(lookStyle, !!css);
    }
    put(accentStyle, look === "paper");
    // Focus mode: only on the apps' own pages, only once the page has drawn itself.
    if (s.toolbar !== undefined && s.fromBackground && !DOCS && !DOCS_HOME) toolbarShown = !!s.toolbar;
    const wantFocus = FOCUS_APP && s.focus && !toolbarShown && !broken;
    const ready = !!writingEl();
    if (wantFocus && ready && !focusOn) {
      put(focusStyle, true);
      focusOn = true;
      putAwayBars();
      window.dispatchEvent(new Event("resize"));   // the app lays itself out again
      setTimeout(() => {
        if (focusOn && !writingVisible()) {
          broken = true;                            // never hide the writing: give up for this page
          put(focusStyle, false); bringBackBars(); focusOn = false;
          window.dispatchEvent(new Event("resize"));
        }
      }, 1500);
    } else if (wantFocus && focusOn) {
      putAwayBars();                                // the app may have drawn a bar again
    } else if (!wantFocus && focusOn) {
      put(focusStyle, false); bringBackBars();
      focusOn = false;
      window.dispatchEvent(new Event("resize"));
    }
    // The button, on the writing app's own page (not sign-in), when focus mode is chosen.
    if (TOP && (DOCS || DOCS_HOME || WORD_TOP)) {
      if (!button) makeButton();
      const show = !!(s.focus && !broken && document.body);
      if (show) {
        // The toolbar showing means focus mode is off for now.
        const words = toolbarShown ? "Focus mode" : "Exit focus mode";
        if (label.textContent !== words) label.textContent = words;
        button.setAttribute("aria-label", words);
      }
      showButton(show);
    }
  }

  function send(message, reply) {
    try {
      chrome.runtime.sendMessage(message, (r) => {
        if (chrome.runtime.lastError) return;
        reply && reply(r);
      });
    } catch (e) { /* the add-on is reloading */ }
  }
  function check() { send({ q: "look" }, (s) => s && apply(Object.assign({ fromBackground: true }, s))); }
  check();
  setInterval(check, 2000);
  document.addEventListener("DOMContentLoaded", check);
})();
