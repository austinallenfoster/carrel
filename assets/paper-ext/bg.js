// Asks the writerdeck panel service whether paper mode is on.
const URL = "http://127.0.0.1:@@PORT@@/api/paper";
chrome.runtime.onMessage.addListener((msg, _sender, reply) => {
  if (msg !== "paper?") return false;
  fetch(URL, { headers: { "X-Writerdeck": "1" }, cache: "no-store" })
    .then((r) => r.json())
    .then((d) => reply(!!d.on))
    .catch(() => reply(false));
  return true; // reply comes later
});

// First install happens a few seconds after Docs has already opened:
// attach paper mode to any Docs page that's already open, without a reload.
chrome.runtime.onInstalled.addListener(async () => {
  const tabs = await chrome.tabs.query({ url: "https://docs.google.com/*" });
  for (const tab of tabs) {
    chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ["paper.js"] }).catch(() => {});
  }
});
