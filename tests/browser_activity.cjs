const assert = require('node:assert/strict'), vm = require('node:vm'), fs = require('node:fs');
const source = fs.readFileSync(require.resolve('../browser/extension/background.js'), 'utf8');
const event = {addListener(){}};
async function browser(userAgent) {
  let now=1000, disconnect, tab={url:'https://youtube.com/watch',windowId:1,active:true,audible:true,mutedInfo:{muted:false}};
  const win={id:1,state:'minimized',focused:true}, messages=[];
  const api={
    action:{setBadgeText:async()=>{},setTitle:async()=>{}},
    declarativeNetRequest:{getDynamicRules:async()=>[],updateDynamicRules:async()=>{}},
    tabs:{query:async()=>[tab],onActivated:event,onUpdated:event,onRemoved:event},
    windows:{getLastFocused:async()=>win,onFocusChanged:event,onBoundsChanged:event,onRemoved:event},
    runtime:{connectNative:()=>({onMessage:event,onDisconnect:{addListener(cb){disconnect=cb}},
             postMessage:m=>messages.push(m),disconnect(){disconnect()}}),onStartup:event,onInstalled:event},
    alarms:{create(){},onAlarm:event}
  };
  const ctx=vm.createContext({chrome:api,navigator:{userAgent},URL,setTimeout,clearTimeout,setInterval(){},Date:{now:()=>now}});
  vm.runInContext(source,ctx);
  const send=async()=>{await vm.runInContext("applyRules({targets:[{domain:'youtube.com',blocked:false}],healthy:true})",ctx);
                       await vm.runInContext('pulse()',ctx);return messages.at(-1)};
  const first=await send();
  assert.equal(first.focused,false); assert.equal(first.tabs[0].audible,true);
  win.state='normal';tab.mutedInfo.muted=true;
  const muted=await send();assert.equal(muted.tabs[0].audible,false);assert.equal(muted.focused,true);
  delete tab.mutedInfo;
  const unknown=await send();assert.equal(unknown.audioSupported,false);assert.equal(unknown.tabs[0].audible,false);
  tab.mutedInfo={muted:false};tab.windowId=2;tab.audible=false;
  const other=await send();assert.equal(other.tabs.length,0,'silent background tabs stay in the browser');
  tab.url='https://www.youtube-nocookie.com/embed/1';tab.audible=true;
  const alias=await send();assert.equal(alias.tabs.length,1,'alias maps to a selected domain');
  assert.equal(alias.observedAt,now/1000);
  // Meter a single active category even when two other categories are
  // blocked. No titles or hosts of unlisted mirrors leave the browser.
  const calls = [];
  api.runtime.getURL = name=>'chrome-extension://fixture/'+name;
  api.tabs.sendMessage = async (id, message)=>{
    calls.push(message);
    return message.categories?.includes('movies') ? 'movies' : false;
  };
  tab.url='https://unlisted.test/play/123';tab.windowId=1;tab.id=42;
  await ctx.applyRules({targets:[],healthy:true,enabled:true,
    series:{blocked:true},shorts:{blocked:true},movies:{blocked:false,settings:{limitMinutes:30}}});
  await ctx.pulse();
  const active = messages.at(-1);
  assert.equal(active.moviesActive,true);
  assert.equal(active.shortsActive,undefined);
  assert.equal(active.moviesSupported && active.shortsSupported,true);
  assert.doesNotMatch(JSON.stringify(active),/unlisted|play\/123/);
  assert.deepEqual(Object.keys(calls[0].redirects).sort(),['series','shorts']);
  assert.deepEqual(Array.from(calls[1].categories),['movies']);
  const before = calls.length;
  await ctx.applyRules({targets:[],healthy:true,enabled:false,shorts:{blocked:true}});
  await ctx.pulse();
  assert.equal(calls.length,before);
  assert.equal(messages.at(-1).moviesActive,undefined);
  let release;
  await vm.runInContext("applyRules({targets:[{domain:'youtube.com',blocked:false}],healthy:true})",ctx);
  api.tabs.query=()=>new Promise(resolve=>{release=resolve});
  const old=vm.runInContext('pulse()',ctx);
  api.tabs.query=async()=>[];
  await vm.runInContext('pulse()',ctx);
  const oldCount=messages.length;
  release([{...tab,windowId:1}]);await old;
  assert.equal(messages.length,oldCount+1);
  assert.equal(messages.at(-1).tabs.length,0,'discard a stale query after focus changes');
  const count=messages.length;now+=5000;
  await vm.runInContext('pulse()',ctx);assert.ok(messages.length>count,'recover from a lost reply');
  disconnect();await vm.runInContext('connect()',ctx);assert.equal(messages.at(-1).focused,false);
  return first;
}
(async()=>{
  assert.equal((await browser('Chrome/131 YaBrowser/26.10 Safari/537.36')).browser,'yandex');
  assert.equal((await browser('Chrome/131 Edg/131')).browser,'edge');
  assert.equal((await browser('Chrome/131')).browser,'chrome');
  console.log('PASS: Chrome, Edge, Yandex focus, minimize, mute, audio capability and reconnect');
})().catch(err=>{console.error(err);process.exitCode=1});
