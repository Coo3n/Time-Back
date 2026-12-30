'use strict';
const api = globalThis.chrome || globalThis.browser;
let port, rules = [], pending = null, lastSignature = '';
const categoryNames = ['series', 'movies', 'shorts'];
const support = Object.fromEntries(categoryNames.map(name=>[name+'Supported',true]));
let attempt = null, categories = {}, mediaNavigation = null;
const browserName = /YaBrowser\//i.test(navigator.userAgent) ? 'yandex' :
  /Edg\//.test(navigator.userAgent) ? 'edge' : 'chrome';
const aliases = {
  'youtube.com':['youtu.be','youtube-nocookie.com','googlevideo.com','youtubei.googleapis.com'],
  'discord.com':['discord.gg','discordapp.com','discordapp.net','discord.media','discordcdn.com']
};
function match(host) {
  host = host.replace(/\.+$/, '');
  const matches = domain => host === domain || host.endsWith('.' + domain);
  return rules.filter(r=>matches(r.domain)).sort((a,b)=>b.domain.length-a.domain.length)[0] ||
    rules.find(r=>aliases[r.domain]?.some(matches)) || rules.find(r=>r.domain==='*');
}
function webPage(tab) {
  try {
    const url = new URL(tab.url);
    if (['http:', 'https:'].includes(url.protocol) &&
        !(url.origin === 'http://127.0.0.1:8876' && url.pathname === '/_timeback/blocked')) return url;
  } catch {}
}
// The document itself decides synchronously whether it still matches. Neither
// URLs nor titles are copied into messages or retained between samples.
async function checkMedia(tab, names, navigation = false, enforce = false) {
  let timeout;
  try {
    const redirect = navigation ? blockedNavigation : blockedPage;
    const redirects = enforce ? Object.fromEntries(names.map(name=>[name,redirect(categories[name])])) : null;
    // Keep series-only sessions compatible with content scripts from 1.2.6.
    const legacy = names.length === 1 && names[0] === 'series';
    const message = legacy ? {type:'timeback-series', redirect:redirects?.series} :
      {type:'timeback-media', categories:names, redirects};
    const response = api.tabs.sendMessage(tab.id, message, {frameId:0});
    if (enforce) return await response;
    // A busy renderer must not stall timekeeping on all the other sites.
    const result = await Promise.race([response, new Promise(done=>{timeout = setTimeout(()=>done(false), 350)})]);
    return legacy && result === true ? 'series' : names.includes(result) && result;
  } catch { return false; } // No content script, e.g. a protected browser page.
  finally { if (timeout) clearTimeout(timeout); }
}
async function pulse() {
  if (!port) return;
  if (pending) {
    if (Date.now() - pending.started < 3000) { pending.again = true; return; }
    port.disconnect();
    port = null; pending = null;
    connect();
    return;
  }
  const request = pending = {started:Date.now(), again:false};
  try {
    const [tabs, win] = await Promise.all([api.tabs.query({}), api.windows.getLastFocused()]);
    if (pending !== request) return;
    // A window/tab change arrived during the two asynchronous reads.
    // Re-sample both together instead of publishing a mix of old and new state.
    if (request.again) { pending = null; return pulse(); }
    const events = [];
    let audioSupported = false;
    for (const tab of tabs) {
      try {
        const url = webPage(tab);
        if (!url) continue;
        if (typeof tab.audible === 'boolean' && typeof tab.mutedInfo?.muted === 'boolean') audioSupported = true;
        const host = url.hostname;
        if (!match(host)) continue;
        const active = tab.active === true && tab.windowId === win.id;
        const audible = tab.audible === true && tab.mutedInfo?.muted === false;
        if (active || audible) events.push({host, active, audible});
      } catch {}
    }
    const focused = win.focused === true && win.state !== 'minimized';
    const pulseData = {browser:browserName, focused, ...support,
      observedAt:request.started/1000, audioSupported, tabs:events.slice(0,500)};
    const metered = categoryNames.filter(name=>categories[name]?.settings?.limitMinutes > 0 && !categories[name].blocked);
    if (metered.length && focused) {
      const tab = tabs.find(t=>t.active && t.windowId === win.id && webPage(t));
      const match = tab && await checkMedia(tab, metered);
      if (match) pulseData[match+'Active'] = true;
      if (pending !== request) return;
      if (request.again) { pending = null; return pulse(); }
    }
    if (attempt) {
      if (focused && Date.now() - attempt.at <= 3000 &&
          tabs.some(t=>t.active && t.id === attempt.tab && t.windowId === win.id &&
            t.url?.split('#')[0] === api.runtime.getURL('blocked.html'))) {
        pulseData.siteAttempt = attempt.at/1000;
      }
      attempt = null;
    }
    port.postMessage(pulseData);
  } catch { if (pending === request) pending = null; }
}
function blockedPage(rule) {
  const page = api.runtime.getURL('blocked.html');
  const {reason, at} = rule.notice || {};
  // Keep the original URL and the rule identity out of history.
  return Number.isSafeInteger(at) && ['limit','schedule'].includes(reason)
    ? page + '#reason=' + reason + '&at=' + at : page;
}
// Only a new main-frame navigation intercepted by a network rule is an
// attempt. A timer expiring in an already open tab is not a new navigation.
function blockedNavigation(rule) {
  const page = blockedPage(rule);
  return page + (page.includes('#') ? '&' : '#') + 'navigation=1';
}
api.runtime.onMessage?.addListener((message, sender) => {
  if (message?.type !== 'site-attempt' || sender.id !== api.runtime.id ||
      sender.frameId !== 0 || !sender.tab?.active || !Number.isInteger(sender.tab.id) ||
      ![...rules,...Object.values(categories)].some(rule=>rule?.blocked && blockedNavigation(rule) === sender.url)) return;
  attempt = {tab:sender.tab.id, at:Date.now()};
  void pulse();
});
async function applyRules(message) {
  const again = pending?.again;
  rules = message.targets || []; pending = null;
  categories = message.enabled === true ? Object.fromEntries(categoryNames.map(name=>[name, message[name]])) : {};
  if (!categoryNames.some(name=>categories[name]?.blocked)) mediaNavigation = null;
  if (again) void pulse();
  await api.action.setBadgeText({text:message.healthy ? '' : '!'});
  await api.action.setTitle({title:message.healthy ? 'Time Back: счётчик подключён' : 'Time Back: открой приложение для проверки службы'});
  const signature = JSON.stringify(rules.map(r => [r.domain,r.blocked,r.notice?.reason,r.notice?.at]));
  if (signature !== lastSignature) {
    const existing = await api.declarativeNetRequest.getDynamicRules();
    const addRules = rules.map((r,i) => ({id:i+1,priority:r.domain === '*' ? 1 : 100+r.domain.length,
      action:r.blocked ? {type:'redirect',redirect:{url:blockedNavigation(r)}} : {type:'allow'},
      condition:r.domain === '*' ? {regexFilter:'^https?://',resourceTypes:['main_frame']} :
        {urlFilter:'||'+r.domain+'^',resourceTypes:['main_frame']}}));
    // The DNR separator ^ does not match the final dot of a fully qualified
    // hostname. Mirror the live tab policy, including aliases below direct rules.
    for (const [i, rule] of rules.entries()) {
      if (rule.domain === '*') continue;
      const {priority, action} = addRules[i];
      const addHost = (domain, weight) => addRules.push({id:addRules.length+1, priority:weight, action,
        condition:{urlFilter:'||'+domain+'^', resourceTypes:['main_frame']}});
      addHost(rule.domain + '.', priority);
      for (const alias of aliases[rule.domain] || []) {
        addHost(alias, 50);
        addHost(alias + '.', 50);
      }
    }
    // A wildcard must not turn a BrowserGuard redirect or a refresh of
    // the local block screen into another extension navigation.
    if (rules.some(r=>r.domain === '*' && r.blocked)) {
      addRules.push({id:addRules.length+1, priority:1000, action:{type:'allow'},
        condition:{regexFilter:'^http://127[.]0[.]0[.]1:8876/_timeback/blocked([?]|$)',resourceTypes:['main_frame']}});
    }
    await api.declarativeNetRequest.updateDynamicRules({removeRuleIds:existing.map(r=>r.id),addRules});
    lastSignature = signature;
  }
  const tabs = await api.tabs.query({});
  const blockedMedia = categoryNames.filter(name=>categories[name]?.blocked);
  for (const tab of tabs) {
    try {
      const url = webPage(tab);
      if (!url) continue;
      const rule = match(url.hostname);
      if (rule?.blocked) {
        try { await api.tabs.sendMessage(tab.id,{type:'timeback-block',host:url.hostname},{frameId:0}); } catch {}
        // The user may have left this page or disabled the rule while we
        // waited for its content script. Never overwrite a pending navigation.
        const live = await api.tabs.get(tab.id);
        const current = match(url.hostname);
        if (live.url !== tab.url || live.pendingUrl || !current?.blocked) continue;
        await api.tabs.update(tab.id,{url:blockedPage(current)});
      } else if (blockedMedia.length && (tab.active || tab.audible)) {
        const navigation = tab.active && mediaNavigation?.id === tab.id && Date.now() - mediaNavigation.at < 12000;
        // Rechecking the live document on each policy tick handles lazy players
        // and same-document navigation, even if neither URL nor title changes.
        void checkMedia(tab, blockedMedia.filter(name=>categories[name]?.blocked), navigation, true);
      }
    } catch {}
  }
}
function connect() {
  if (port) return;
  try {
    const channel = port = api.runtime.connectNative('local.timeback.browser');
    port.onMessage.addListener(message => {
      if (port === channel) applyRules(message).catch(()=>{});
    });
    port.onDisconnect.addListener(() => {
      void api.runtime.lastError;
      if (port !== channel) return;
      port = null; pending = null;
      api.action.setBadgeText({text:'!'});
      api.action.setTitle({title:'Time Back: подключи браузер в настройках приложения'});
    });
    pending = {started:Date.now(), again:false};
    port.postMessage({browser:browserName,focused:false,audioSupported:false,...support,tabs:[]});
  } catch { port = null; pending = null; }
}
api.tabs.onActivated.addListener(()=>pulse());
api.tabs.onUpdated.addListener((id, change, tab)=>{
  if (change?.url && categoryNames.some(name=>categories[name]?.blocked) && tab?.active) {
    mediaNavigation = webPage(tab) ? {id, at:Date.now()} : null;
  }
  void pulse();
});
api.tabs.onRemoved?.addListener(()=>pulse());
api.windows.onFocusChanged.addListener(()=>pulse());
api.windows.onBoundsChanged?.addListener(()=>pulse());
api.windows.onRemoved?.addListener(()=>pulse());
api.runtime.onStartup.addListener(connect);
api.runtime.onInstalled.addListener(connect);
api.alarms.create('reconnect',{periodInMinutes:0.5});
api.alarms.onAlarm.addListener(()=>{connect();pulse();});
setInterval(()=>{connect();pulse();},1000);
connect();
