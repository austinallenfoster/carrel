#!/usr/bin/env python3
"""The look add-on on the real Google Docs (a public document, not signed in), in Chromium
with the add-on loaded and a stand-in for the panel service. Takes a picture of each look,
of focus mode, and of the toolbar brought back with the ghost button, and checks what focus
mode hid.  Needs the internet and Playwright:
    pip install playwright && playwright install --with-deps chromium
    xvfb-run python3 tests/look-real.py OUTDIR
"""
import http.server, json, os, shutil, sys, tempfile, threading, time
from pathlib import Path
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parent.parent
OUT = Path(sys.argv[1] if len(sys.argv) > 1 else "look-real"); OUT.mkdir(parents=True, exist_ok=True)
PORT = 8099
DOCS = [   # public documents, viewable without signing in; the first that opens is used
    "https://docs.google.com/document/d/1SO_iWam1VQ33WU082Rj3BRsQj5PzkrC8kZ-uyLvujkM/edit",
    "https://docs.google.com/document/d/1wsGKdiH2lOxsSlqNV_bKXDEmOlSlTHqiUF372sQahnE/edit",
    "https://docs.google.com/document/d/1DoJiBjxGtsBeeVYHzMWyUZ0xJZFJ497uSK1H-xyS1tY/edit",
    "https://docs.google.com/document/d/16YimkR6cN_tbN8iLC7P6AZiRipdjpseotKZK-pbUDZ0/edit",
]
state = {"look": "color", "focus": False}
WORD_PROBE = r"""() => {
  const w = document.querySelector("#WACViewPanel, #PageContentContainer, #WACViewPanel_EditingElement, [role='document']");
  const r = w ? w.getBoundingClientRect() : null;
  const ids = [...document.querySelectorAll("body *")].filter((e) => {
    const b = e.getBoundingClientRect(); return b.width > 300 && b.height > 16 && b.height < 220 && e.id; })
    .slice(0, 40).map((e) => { const b = e.getBoundingClientRect();
      return "  #" + e.id + " " + Math.round(b.top) + "+" + Math.round(b.height) + (e.classList.contains("haint-focus-away") ? " AWAY" : ""); });
  let c = document.elementFromPoint(innerWidth / 2, innerHeight / 2), chain = [];
  while (c && c !== document.body && chain.length < 12) { const b = c.getBoundingClientRect();
    chain.push(c.tagName.toLowerCase() + (c.id ? "#" + c.id : "") + "[" + Math.round(b.top) + "+" + Math.round(b.height) + "]"); c = c.parentElement; }
  return "middle " + chain.join(" < ") + "\n"
    + "writing " + (w ? (w.id || w.getAttribute("role")) + " top " + Math.round(r.top) + " h " + Math.round(r.height) : "none")
    + " away " + document.querySelectorAll(".haint-focus-away").length + " filter " + !!document.getElementById("haint-paper")
    + " styles " + document.querySelectorAll("style").length + "\n" + ids.join("\n");
}"""

class Panel(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps(state).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Access-Control-Allow-Origin", "*"); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *a): pass

threading.Thread(target=http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Panel).serve_forever, daemon=True).start()

ext = Path(tempfile.mkdtemp()) / "ext"
shutil.copytree(ROOT / "assets/paper-ext", ext)
for f in list(ext.glob("*.js")) + list(ext.glob("*.json")):
    f.write_text(f.read_text().replace("@@PORT@@", str(PORT)))

fails = []
def check(name, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + name + (f": {detail}" if detail else ""), flush=True)
    if not ok: fails.append(name)

PROBE = """() => {
  const vis = (s) => { const e = document.querySelector(s); if (!e) return "absent";
    const r = e.getBoundingClientRect(); return getComputedStyle(e).display === "none" || r.height === 0 ? "hidden" : "shown " + Math.round(r.height); };
  const ed = document.querySelector("#docs-editor"); const r = ed ? ed.getBoundingClientRect() : null;
  return { minimal: new URLSearchParams(location.search).get("rm") === "minimal", chrome: vis("#docs-chrome"), toolbar: vis("#docs-toolbar-wrapper"), menubar: vis("#docs-menubar"),
           ruler: vis("#kix-horizontal-ruler"), header: vis("#docs-header"), banner: vis("#docs-titlebar-container"),
           editor: r ? [Math.round(r.top), Math.round(r.height), Math.round(r.width)] : null,
           button: !!document.querySelector("button.haint-ghost"),
           label: (document.querySelector("button.haint-ghost .haint-ghost-label") || {}).textContent || null,
           styles: [...document.querySelectorAll("style")].filter((s) => /display: none !important|haint|grayscale/.test(s.textContent)).length,
           editorBg: ed ? getComputedStyle(document.querySelector(".kix-appview-editor") || ed).backgroundColor : null,
           bodyBg: getComputedStyle(document.body).backgroundColor };
}"""

with sync_playwright() as p:
    prof = tempfile.mkdtemp()
    ctx = p.chromium.launch_persistent_context(prof, headless=False, viewport={"width": 1440, "height": 860},
        args=[f"--disable-extensions-except={ext}", f"--load-extension={ext}", "--no-sandbox"])
    page = ctx.new_page()
    logs = []
    page.on("console", lambda m: logs.append(f"[{m.type}] {m.text}"))
    page.on("pageerror", lambda e: logs.append(f"[pageerror] {e}"))
    url = None
    for u in DOCS:
        try:
            page.goto(u, wait_until="domcontentloaded", timeout=45000)
            page.wait_for_selector("#docs-editor", timeout=30000)
            url = u; break
        except Exception as e:
            print(f"note: {u} didn't open: {e}".splitlines()[0])
    check("a public Google Doc opened", url is not None)
    if not url:
        page.screenshot(path=str(OUT / "docs-failed.png")); sys.exit(1)
    time.sleep(4)

    def shot(name, look, focus, wait=5):
        state.update(look=look, focus=focus)
        time.sleep(wait)
        page.screenshot(path=str(OUT / f"docs-{name}.png"))
        info = page.evaluate(PROBE)
        (OUT / f"docs-{name}.json").write_text(json.dumps(info, indent=1))
        print(f"      {name}: {json.dumps(info)}", flush=True)
        return info

    a = shot("1-color", "color", False)
    check("the page as Google draws it has its menus", a["chrome"].startswith("shown"), a["chrome"])
    b = shot("2-paper", "paper", False)
    c = shot("3-paper-focus", "paper", True, wait=12)
    check("focus mode opens Docs' own minimal editor", c["minimal"])
    check("focus mode hides the menus and toolbar", c["chrome"] in ("hidden", "absent") and not c["toolbar"].startswith("shown"),
          f'chrome {c["chrome"]}, toolbar {c["toolbar"]}')
    check("focus mode keeps the writing", bool(c["editor"]) and c["editor"][1] > 300, str(c["editor"]))
    check("the ghost button is there", c["button"])
    if c["button"]:
        check("in focus mode the ghost says Exit focus mode", c["label"] == "Exit focus mode", str(c["label"]))
        page.hover("button.haint-ghost"); time.sleep(0.6)
        page.screenshot(path=str(OUT / "docs-3b-ghost-hover.png"))
        op = page.evaluate("() => getComputedStyle(document.querySelector('.haint-ghost-label')).opacity")
        check("hovering the ghost shows its label", float(op) > 0.9, op)
        page.mouse.move(400, 400); time.sleep(0.6)
        op = page.evaluate("() => getComputedStyle(document.querySelector('.haint-ghost-label')).opacity")
        check("and the label goes away after", float(op) < 0.1, op)
        page.click("button.haint-ghost"); time.sleep(12)
        d = page.evaluate(PROBE); page.screenshot(path=str(OUT / "docs-4-toolbar-back.png"))
        print(f"      4-toolbar-back: {json.dumps(d)}")
        check("the ghost button brings the toolbar back", d["chrome"].startswith("shown"), d["chrome"])
        check("with the toolbar back the ghost says Focus mode", d["label"] == "Focus mode", str(d["label"]))
        page.hover("button.haint-ghost"); time.sleep(0.6)
        page.screenshot(path=str(OUT / "docs-4b-ghost-hover.png"))
        page.click("button.haint-ghost"); time.sleep(12)
        e = page.evaluate(PROBE); page.screenshot(path=str(OUT / "docs-5-toolbar-away.png"))
        check("and takes it away again", e["chrome"] in ("hidden", "absent"), e["chrome"])
    shot("6-paper-focus", "paper", True, wait=8)
    g = shot("7-color-regular", "color", False, wait=12)
    check("focus mode off: Docs as usual again", not g["minimal"] and g["chrome"].startswith("shown"), g["chrome"])
    # The page's structure, for working out what to hide.
    html = page.evaluate("""() => [...document.querySelectorAll('body > *, #docs-editor-container > *, #docs-chrome > *, .kix-appview-editor-container > *')]
        .map((e) => e.tagName.toLowerCase() + (e.id ? '#' + e.id : '') + (e.className && typeof e.className === 'string' ? '.' + e.className.trim().split(/\\s+/).join('.') : '')
          + ' ' + Math.round(e.getBoundingClientRect().height)).join('\\n')""")
    (OUT / "docs-structure.txt").write_text(html)
    # Word's page (the Office viewer, which shares Word's frame and writing area, since
    # Word itself needs an account): what focus mode puts away there.
    WORDDOC = "https://view.officeapps.live.com/op/view.aspx?src=https%3A%2F%2Fcalibre-ebook.com%2Fdownloads%2Fdemos%2Fdemo.docx"
    try:
        state.update(look="color", focus=False)
        page.goto(WORDDOC, wait_until="domcontentloaded", timeout=45000); time.sleep(15)
        page.screenshot(path=str(OUT / "word-1-color.png"))
        def frames_info():
            out = []
            for f in page.frames:
                try:
                    out.append(f.url[:90] + "\n" + f.evaluate(WORD_PROBE))
                except Exception as e:
                    out.append(f.url[:90] + " (unreadable: " + str(e).splitlines()[0] + ")")
            return "\n".join(out)
        (OUT / "word-structure-1.txt").write_text(frames_info())
        state.update(look="paper", focus=True); time.sleep(6)
        page.screenshot(path=str(OUT / "word-2-paper-focus.png"))
        if page.query_selector("button.haint-ghost"):
            page.hover("button.haint-ghost"); time.sleep(0.6)
            page.screenshot(path=str(OUT / "word-2b-ghost-hover.png"))
            check("Word's ghost says Exit focus mode on hover",
                  page.evaluate("() => document.querySelector('.haint-ghost-label').textContent") == "Exit focus mode")
            page.mouse.move(400, 400)
        info = frames_info(); (OUT / "word-structure-2.txt").write_text(info)
        check("the look reaches Word's page", "filter true" in info, "see word-structure-2.txt")
        check("focus mode puts Word's menus and status bar away", "#AppHeaderPanel" not in info and "#WACRibbonPanel" not in info
              and "#WACStatusBarContainer" not in info, "see word-structure-2.txt")
        print(info[:3000])
    except Exception as e:
        print(f"note: Word's page didn't open: {e}".splitlines()[0])
    (OUT / "console.txt").write_text("\n".join(logs))
    ctx.close()

print("ALL REAL-SITE CHECKS PASSED" if not fails else f"{len(fails)} FAILED: {', '.join(fails)}")
sys.exit(1 if fails else 0)
