'use strict';
let targets = [], pending = false;
async function tick() {
  if (pending) return;
  pending = true;
  try {
    const [tabs, win] = await Promise.all([browser.tabs.query({}), browser.windows.getLastFocused()]);
    const pulse = safariPulse(tabs, win, targets.map(t => t.domain));
    const response = await browser.runtime.sendNativeMessage('local.focuswindow.mac', pulse);
    targets = Array.isArray(response?.targets) ? response.targets : [];
    // Proxy blocks new requests; unload existing pages to stop buffered media.
    await enforceSafariResponse(browser, response);
  } catch { targets = []; }
  finally { pending = false; }
}
browser.tabs.onActivated.addListener(tick);
browser.tabs.onUpdated.addListener(tick);
browser.windows.onFocusChanged.addListener(tick);
setInterval(tick, 1000);
tick();
