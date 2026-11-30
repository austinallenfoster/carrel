// Paper mode: the writing app in grayscale, a touch more contrast. Checks every 2 seconds.
const style = document.createElement("style");
style.textContent = "html { filter: grayscale(1) contrast(1.05) !important; }";
function check() {
  try {
    chrome.runtime.sendMessage("paper?", (on) => {
      if (chrome.runtime.lastError) return;
      if (on && !style.isConnected) (document.head || document.documentElement).appendChild(style);
      if (!on && style.isConnected) style.remove();
    });
  } catch (e) { /* extension reloading */ }
}
check();
setInterval(check, 2000);
