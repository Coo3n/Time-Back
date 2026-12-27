'use strict';
function safariBlockedTarget(rawURL, targets) {
  let url; try { url = new URL(rawURL); } catch { return null; }
  if (!['http:', 'https:'].includes(url.protocol)) return null;
  const matches = targets.filter(rule => typeof rule?.domain === 'string' &&
    (rule.domain === '*' || url.hostname === rule.domain || url.hostname.endsWith('.' + rule.domain)));
  matches.sort((a, b) => b.domain.length - a.domain.length);
  return matches[0]?.blocked === true ? matches[0] : null;
}
async function enforceSafariResponse(api, response) {
  // Never apply cached restrictions or a response from a stale native worker.
  if (response?.healthy !== true || !Array.isArray(response.targets)) return;
  const tabs = await api.tabs.query({});
  for (const tab of tabs) {
    if (!Number.isInteger(tab.id) || !safariBlockedTarget(tab.url, response.targets)) continue;
    try {
      // Pause buffered HTML media first, then unload the entire page (including
      // Web Audio) even if content-script injection/permissions are unavailable.
      try { await api.tabs.sendMessage(tab.id, {type: 'timeback-block'}); } catch {}
      await api.tabs.update(tab.id, {url: api.runtime.getURL('blocked.html')});
    } catch { /* A tab may have closed while the native response was in flight. */ }
  }
}
if (typeof module !== 'undefined') module.exports = {safariBlockedTarget, enforceSafariResponse};
