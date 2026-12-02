// Haint Blue look add-on, background part.
const PANEL = "http://127.0.0.1:@@PORT@@";
const HEADERS = { "X-Writerdeck": "1", "Content-Type": "application/json" };
const PAGES = ["https://docs.google.com/*", "https://word.cloud.microsoft/*", "https://*.officeapps.live.com/*",
               "https://onedrive.live.com/*", "https://*.sharepoint.com/*",
               // sign-in pages
               "https://login.live.com/*", "https://login.microsoftonline.com/*", "https://login.microsoft.com/*",
               "https://account.live.com/*", "https://accounts.google.com/*"];

// Tabs where the writer brought the toolbar back (the ghost button), until the page reloads.
const toolbarShown = new Set();

// The look and focus mode, from the Haint Blue panel service; and the ghost button's choice.
chrome.runtime.onMessage.addListener((msg, sender, reply) => {
  const tab = sender.tab ? sender.tab.id : -1;
  if (msg && msg.q === "toolbar") {
    if (msg.show) toolbarShown.add(tab); else toolbarShown.delete(tab);
    reply({ ok: true });
    return false;
  }
  if (!(msg && msg.q === "look") && msg !== "paper?") return false;
  fetch(PANEL + "/api/look", { headers: HEADERS, cache: "no-store" })
    .then((r) => r.json())
    .then((d) => {
      if (msg === "paper?") return reply(d.look === "paper");   // a page still running 1.2's script
      reply({ look: d.look, focus: !!d.focus, toolbar: toolbarShown.has(tab) });
    })
    .catch(() => reply(msg === "paper?" ? false : { look: "color", focus: false, toolbar: false }));
  return true; // reply comes later
});

chrome.webNavigation.onCommitted.addListener((d) => {
  if (d.frameId === 0) toolbarShown.delete(d.tabId);
});
chrome.tabs.onRemoved.addListener((tab) => toolbarShown.delete(tab));

// First install (or an update) happens while the app is already open: attach the look to
// every page and frame already open, without a reload.
chrome.runtime.onInstalled.addListener(async () => {
  const tabs = await chrome.tabs.query({ url: PAGES });
  for (const tab of tabs) {
    chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, files: ["look.js"] }).catch(() => {});
  }
});

// Blocked-sites log: tell the panel about every page or frame the Haint Blue lock refused,
// so a test session shows exactly which addresses an app still needs.
chrome.webNavigation.onErrorOccurred.addListener((d) => {
  if (!String(d.error).includes("BLOCKED_BY_ADMINISTRATOR")) return;
  fetch(PANEL + "/api/blocked", { method: "POST", headers: HEADERS,
                                  body: JSON.stringify({ url: d.url, frame: d.frameId !== 0 }) }).catch(() => {});
});
