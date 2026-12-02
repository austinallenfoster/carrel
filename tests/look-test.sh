#!/bin/bash
# The look add-on's page script (assets/paper-ext/look.js) in a headless browser, on a page
# shaped like a Google Docs document: the Haint look (its filter), focus mode, the ghost button, the
# toolbar coming back, and focus mode giving up rather than hiding the writing.
set -euo pipefail
cd "$(dirname "$0")/.."
CHROME=${CHROME:-$(command -v chromium || command -v chromium-browser || command -v google-chrome || true)}
[[ -n $CHROME ]] || { echo "SKIP: no browser"; exit 0; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
page() {   # name, look, focus, toolbar, editor height
  cat > "$T/$1.html" <<HTML
<!doctype html><html><head><script>
window.__haintHost = "docs.google.com"; window.__haintPath = "/document/d/test/edit";
try { sessionStorage.setItem("haintToolbar", "$4" === "true" ? "1" : ""); } catch (e) {}
window.chrome = { runtime: { lastError: null, getURL: (p) => p,
  sendMessage: (m, cb) => cb(m.q === "look" ? { look: "$2", focus: $3, toolbar: $4 } : { ok: true }) } };
</script><script src="$PWD/assets/paper-ext/look.js"></script></head>
<body><div id="docs-chrome" style="height:120px">menus</div>
<div id="docs-editor-container"><div id="docs-editor" style="height:$5">the page</div></div>
<pre id="out"></pre>
<script>setTimeout(() => {
  const c = getComputedStyle(document.getElementById("docs-chrome")).display;
  const veil = !!document.getElementById("haint-look") && [...document.querySelectorAll("style")].some((s) => s.textContent.includes("url(#haint-look)"));
  const button = !!document.querySelector("button.haint-ghost[aria-label]");
  const gray = [...document.querySelectorAll("style")].some((s) => s.textContent.includes("grayscale"));
  const min = new URLSearchParams(location.search).get("rm") === "minimal";
  document.getElementById("out").textContent = "RESULT min=" + min + " chrome=" + c + " veil=" + veil + " button=" + button + " gray=" + gray;
}, 3500);</script></body></html>
HTML
}
run() {   # name, expected
  local got
  got=$("$CHROME" --headless=new --no-sandbox --disable-gpu --allow-file-access-from-files \
    --virtual-time-budget=6000 --dump-dom "file://$T/$1.html" 2>/dev/null | grep -o 'RESULT min=[a-z]* chrome=[a-z][^<]*' | head -n 1 || true)
  if [[ $got == "RESULT $2" ]]; then echo "ok    $1: $2"; else echo "FAIL  $1: wanted '$2', got '$got'"; fail=1; fi
}
page haint-focus haint true false 600px;   run haint-focus "min=true chrome=none veil=true button=true gray=false"
page paper-regular paper false false 600px; run paper-regular "min=false chrome=block veil=false button=false gray=true"
page toolbar-back haint true true 600px;   run toolbar-back "min=false chrome=block veil=true button=true gray=false"
page color-focus color true false 600px;   run color-focus "min=true chrome=none veil=false button=true gray=false"
page writing-hidden haint true false "40px !important"; run writing-hidden "min=true chrome=block veil=true button=false gray=false"
exit $fail
