'use strict';
// Pure collection: never substitute media-playing or network traffic for audio.
function safariPulse(tabs, win, domains) {
  const events = []; let audioSupported = true, inspected = false;
  for (const tab of tabs) {
    let url; try { url = new URL(tab.url); } catch { continue; }
    if (!['http:', 'https:'].includes(url.protocol)) continue;
    inspected = true;
    if (typeof tab.audible !== 'boolean' || typeof tab.mutedInfo?.muted !== 'boolean') audioSupported = false;
    if (!domains.some(domain => domain === '*' || url.hostname === domain || url.hostname.endsWith('.' + domain))) continue;
    events.push({host: url.hostname, active: tab.active === true && tab.windowId === win.id,
      audible: tab.audible === true && tab.mutedInfo?.muted === false});
  }
  return {schema: 1, focused: win.focused === true && win.state !== 'minimized',
    audioSupported: inspected && audioSupported, tabs: events.slice(0, 500)};
}
if (typeof module !== 'undefined') module.exports = {safariPulse};
