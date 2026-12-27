'use strict';
const matchSafariDomain = typeof module !== 'undefined' ? require('./pulse.js').safariDomain : safariDomain;
function safariBlockedTarget(rawURL, targets) {
  let url; try { url = new URL(rawURL); } catch { return null; }
  const domain = matchSafariDomain(url, targets.map(rule => rule?.domain));
  const target = domain && targets.find(rule => rule?.domain === domain);
  return target?.blocked === true ? target : null;
}
async function enforceSafariResponse(api, response) {
  // Never apply cached restrictions or a response from a stale native worker.
  if (response?.healthy !== true || !Array.isArray(response.targets)) return;
  const tabs = await api.tabs.query({});
  for (const tab of tabs) {
    if (!Number.isInteger(tab.id) || !safariBlockedTarget(tab.url, response.targets)) continue;
    try {
      if ((await api.tabs.get(tab.id)).url !== tab.url) continue;
      // Pause buffered HTML media first, then unload the entire page (including
      // Web Audio) even if content-script injection/permissions are unavailable.
      try { await api.tabs.sendMessage(tab.id, {type: 'timeback-block'}); } catch {}
      // The user can navigate while the content script is handling the pause.
      if ((await api.tabs.get(tab.id)).url !== tab.url) continue;
      await api.tabs.update(tab.id, {url: api.runtime.getURL('blocked.html')});
    } catch { /* A tab may have closed while the native response was in flight. */ }
  }
}
if (typeof module !== 'undefined') module.exports = {safariBlockedTarget, enforceSafariResponse};
