'use strict';
// Match the native agent's precedence: explicit domain, alias, then wildcard.
const safariAliases = new Map([
  ['youtube.com', ['youtu.be', 'youtube-nocookie.com', 'googlevideo.com', 'youtubei.googleapis.com']],
  ['discord.com', ['discord.gg', 'discordapp.com', 'discordapp.net', 'discord.media', 'discordcdn.com']]
]);
function safariDomain(url, domains) {
  if (!['http:', 'https:'].includes(url.protocol)) return null;
  const host = url.hostname.replace(/\.+$/, '');
  if (host === '127.0.0.1' && url.port === '8876' && url.pathname === '/_timeback/blocked') return null;
  const matches = name => host === name || host.endsWith('.' + name);
  let direct, alias, wildcard, specificity = 0;
  for (const domain of domains) {
    if (typeof domain !== 'string') continue;
    const name = domain.replace(/^\*\./, '');
    if (name === '*') wildcard = domain;
    else if (matches(name) && name.length > specificity) { direct = domain; specificity = name.length; }
    else if (safariAliases.get(name)?.some(matches)) alias = domain;
  }
  return direct || alias || wildcard || null;
}

// Pure collection: never substitute media-playing or network traffic for audio.
function safariPulse(tabs, win, domains) {
  const events = []; let audioSupported = true, inspected = false;
  for (const tab of tabs) {
    let url; try { url = new URL(tab.url); } catch { continue; }
    if (!['http:', 'https:'].includes(url.protocol)) continue;
    inspected = true;
    if (typeof tab.audible !== 'boolean' || typeof tab.mutedInfo?.muted !== 'boolean') audioSupported = false;
    const domain = safariDomain(url, domains);
    if (!domain) continue;
    events.push({host: domain.replace(/^\*\./, ''), active: tab.active === true && tab.windowId === win.id,
      audible: tab.audible === true && tab.mutedInfo?.muted === false});
  }
  return {schema: 1, focused: win.focused === true && win.state !== 'minimized',
    audioSupported: inspected && audioSupported, tabs: events.slice(0, 500)};
}
if (typeof module !== 'undefined') module.exports = {safariPulse, safariDomain};
