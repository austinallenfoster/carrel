// Carrel paper mode add-on, background part.
const PANEL = "http://127.0.0.1:@@PORT@@";
const HEADERS = { "X-Writerdeck": "1", "Content-Type": "application/json" };
const PAGES = ["https://docs.google.com/*", "https://word.cloud.microsoft/*", "https://*.officeapps.live.com/*",
               "https://onedrive.live.com/*", "https://*.sharepoint.com/*",
               // sign-in pages
               "https://login.live.com/*", "https://login.microsoftonline.com/*", "https://login.microsoft.com/*",
               "https://account.live.com/*", "https://accounts.google.com/*"];

// Asks the Carrel panel service whether paper mode is on.
chrome.runtime.onMessage.addListener((msg, _sender, reply) => {
  if (msg !== "paper?") return false;
  fetch(PANEL + "/api/paper", { headers: HEADERS, cache: "no-store" })
    .then((r) => r.json())
    .then((d) => reply(!!d.on))
    .catch(() => reply(false));
  return true; // reply comes later
});

// First install happens a few seconds after the app has already opened:
// attach paper mode to any page that's already open, without a reload.
chrome.runtime.onInstalled.addListener(async () => {
  const tabs = await chrome.tabs.query({ url: PAGES });
  for (const tab of tabs) {
    chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ["paper.js"] }).catch(() => {});
  }
});

// Blocked-sites log: tell the panel about every page or frame the Carrel lock refused,
// so a test session shows exactly which addresses an app still needs.
chrome.webNavigation.onErrorOccurred.addListener((d) => {
  if (!String(d.error).includes("BLOCKED_BY_ADMINISTRATOR")) return;
  fetch(PANEL + "/api/blocked", { method: "POST", headers: HEADERS,
                                  body: JSON.stringify({ url: d.url, frame: d.frameId !== 0 }) }).catch(() => {});
});
