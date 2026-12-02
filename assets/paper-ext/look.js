// Haint Blue's look for Google Docs and Word (and their sign-in pages), asked of the panel
// service every two seconds through the add-on's background part:
//   haint  paper-toned (white becomes Haint Blue's paper), Caslon in the few words of the
//          app's own frame; the writing itself keeps its own fonts and colors
//   paper  grayscale, a touch more contrast (the screen also goes warm: carrel-paper)
//   color  as the app comes
// Focus mode: just the page. The app's menus, toolbars and side panels are hidden, and a
// small ghost button at the bottom right brings them back (for this page, until it's
// reloaded). It only hides what it finds; if the page doesn't look the way it expects, or
// the writing area would end up hidden, it leaves the app as it is.
(() => {
  if (window.__haintLook) return;            // injected twice (install, then page load)
  window.__haintLook = true;
  const TOP = window.top === window;
  const HOST = window.__haintHost || location.host;       // (__haint*: tests/look-test.sh)
  const PATH = window.__haintPath || location.pathname;
  const DOCS = HOST === "docs.google.com" && PATH.startsWith("/document/d/");
  const WORD_TOP = HOST === "word.cloud.microsoft" || HOST === "onedrive.live.com" || HOST.endsWith(".sharepoint.com");
  const WORD_FRAME = HOST.endsWith(".officeapps.live.com");
  const PAPER = "#f6f4ef", INK = "#1d1c1a", PORCH = "#b8dee0", TEAL = "#2f6b70";
  const GHOST = "M86 5 C108 5 123 21 122 44 C121 58 119 67 121 79 C125 101 131 124 137 146 C141 161 144 173 147 183 C139 177 131 177 125 185 C117 175 105 175 97 187 C89 177 75 177 65 189 C55 181 41 181 27 189 C19 185 11 185 3 191 C17 172 31 150 41 122 C49 100 53 84 54 71 C55 61 53 54 53 44 C53 21 66 5 86 5 Z";

  // What focus mode hides, per app. Anything not on the page is simply skipped.
  const FOCUS_HIDE = DOCS ? [
    "#docs-chrome",                                   // title, menus and toolbar
    ".left-sidebar-container", ".navigation-widget",  // outline and tabs
    "#docs-side-toolbar", ".companion-app-switcher-container", "#docs-companion-app-switcher",
    ".docs-companion-app-switcher-container", ".docs-explore-widget",
    "#kix-horizontal-ruler", ".kix-horizontal-ruler-container", ".kix-vertical-ruler",
  ] : WORD_TOP ? [
    "#O365_NavHeader", "#officeHeader", "#HeaderContainer", "[data-automation-id='officeHeader']",
  ] : WORD_FRAME ? [
    "#RibbonContainer", "#Ribbon", "#ribbon", ".ms-Ribbon", "[data-automation-id='Ribbon']",
    "#SimplifiedRibbonContainer", "#Fluent-Ribbon",
  ] : [];
  // The writing area that must stay visible.
  const WRITING = DOCS ? "#docs-editor" : WORD_FRAME ? "#WACViewPanel, #PageContentContainer, [role='document']" : null;
  const FOCUS_APP = DOCS || WORD_TOP || WORD_FRAME;

  const paperStyle = document.createElement("style");
  paperStyle.textContent = "html { filter: grayscale(1) contrast(1.05) !important; }";

  const haintStyle = document.createElement("style");
  haintStyle.textContent = `
    ::selection { background: rgba(127, 182, 187, 0.45); }
    input, textarea, [contenteditable] { caret-color: ${TEAL}; }
    .docs-title-input, #docs-title-widget, #docs-menubar .menu-button {
      font-family: "Libre Caslon Text", Georgia, serif !important; }`;

  const focusStyle = document.createElement("style");
  focusStyle.textContent = FOCUS_HIDE.length ? FOCUS_HIDE.join(",\n") + " { display: none !important; }" : "";

  // The Haint look: everything multiplied by paper, so white becomes paper and ink stays
  // ink. One layer over the whole tab (iframes included), which clicks pass through.
  let veil = null;
  function makeVeil() {
    veil = document.createElement("div");
    veil.setAttribute("aria-hidden", "true");
    veil.style.cssText = `position:fixed;inset:0;pointer-events:none;z-index:2147483646;
      background:${PAPER};mix-blend-mode:multiply;`;
  }

  let fontLoaded = false;
  function loadFont() {
    if (fontLoaded || !window.FontFace || !chrome.runtime || !chrome.runtime.getURL) return;
    fontLoaded = true;
    try {
      const f = new FontFace("Libre Caslon Text", `url(${chrome.runtime.getURL("fonts/LibreCaslonText.woff2")})`);
      f.load().then((ff) => document.fonts.add(ff)).catch(() => {});
    } catch (e) { /* no font: the fallback serif */ }
  }

  // The ghost button: toolbar back, toolbar away.
  let button = null;
  function makeButton() {
    button = document.createElement("button");
    button.type = "button";
    button.style.cssText = `position:fixed;right:18px;bottom:18px;width:44px;height:44px;border-radius:22px;
      border:0;padding:0;margin:0;background:${INK};cursor:pointer;z-index:2147483647;opacity:0.82;
      display:flex;align-items:center;justify-content:center;box-shadow:0 1px 4px rgba(0,0,0,.25);`;
    button.innerHTML = `<svg width="20" height="26" viewBox="0 0 150 194" aria-hidden="true"><path fill="${PORCH}" d="${GHOST}"/></svg>`;
    button.addEventListener("mouseenter", () => (button.style.opacity = "1"));
    button.addEventListener("mouseleave", () => (button.style.opacity = "0.82"));
    button.addEventListener("click", () => {
      send({ q: "toolbar", show: !toolbarShown }, () => check());
    });
  }

  const root = () => document.head || document.documentElement;
  const put = (el, on, where) => {
    if (on && !el.isConnected) (where || root()).appendChild(el);
    if (!on && el.isConnected) el.remove();
  };

  let toolbarShown = false, focusOn = false, broken = false;
  function writingVisible() {
    if (!WRITING) return true;
    const w = document.querySelector(WRITING);
    if (!w) return false;
    const r = w.getBoundingClientRect();
    return r.height > 150 && r.width > 150;
  }

  function apply(s) {
    const look = s.look || "haint";
    put(paperStyle, look === "paper");
    put(haintStyle, look === "haint");
    if (look === "haint") loadFont();
    if (TOP) {
      if (!veil) makeVeil();
      put(veil, look === "haint", document.documentElement);
    }
    // Focus mode: only on the apps' own pages, only once the page has drawn itself.
    toolbarShown = !!s.toolbar;
    const wantFocus = FOCUS_APP && s.focus && !toolbarShown && !broken;
    const ready = !DOCS || document.querySelector("#docs-editor");
    if (wantFocus && ready && !focusOn) {
      put(focusStyle, true);
      focusOn = true;
      window.dispatchEvent(new Event("resize"));   // the app lays itself out again
      setTimeout(() => {
        if (focusOn && WRITING && document.querySelector(WRITING) && !writingVisible()) {
          broken = true;                            // never hide the writing: give up for this page
          put(focusStyle, false); focusOn = false;
          window.dispatchEvent(new Event("resize"));
        }
      }, 1500);
    } else if (!wantFocus && focusOn) {
      put(focusStyle, false);
      focusOn = false;
      window.dispatchEvent(new Event("resize"));
    }
    // The button, on the writing app's own page (not sign-in), when focus mode is chosen.
    if (TOP && (DOCS || WORD_TOP)) {
      if (!button) makeButton();
      const show = s.focus && !broken && document.body;
      if (show) {
        button.title = toolbarShown ? "Hide the toolbar (focus mode)" : "Show the toolbar";
        button.setAttribute("aria-label", button.title);
      }
      put(button, show, document.body);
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
  function check() { send({ q: "look" }, (s) => s && apply(s)); }
  check();
  setInterval(check, 2000);
  document.addEventListener("DOMContentLoaded", check);
})();
