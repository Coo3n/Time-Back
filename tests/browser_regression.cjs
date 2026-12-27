const assert = require('node:assert/strict'), vm = require('node:vm'), fs = require('node:fs');
const noop = ()=>{}, event = {addListener:noop};
(async()=>{
  const updates = [];
  let installed = [];
  const tabs = [
    {id:1,url:'chrome-extension://timeback/blocked.html'},
    {id:2,url:'chrome://extensions/'},
    {id:3,url:'https://example.com/'}
  ];
  const api = {
    action:{setBadgeText:async()=>{},setTitle:async()=>{}},
    declarativeNetRequest:{
      getDynamicRules:async()=>installed,
      updateDynamicRules:async({addRules})=>{installed=addRules}
    },
    tabs:{
      query:async()=>tabs.map(tab=>({...tab})),
      get:async id=>tabs.find(tab=>tab.id===id),
      sendMessage:async()=>{},update:async id=>updates.push(id),onActivated:event,onUpdated:event
    },
    windows:{onFocusChanged:event},
    runtime:{
      connectNative:()=>({onMessage:event,onDisconnect:event,postMessage:noop}),
      getURL:p=>'chrome-extension://timeback/'+p,onStartup:event,onInstalled:event
    },
    alarms:{create:noop,onAlarm:event}
  };
  const ctx=vm.createContext({chrome:api,navigator:{userAgent:'Chrome/131'},URL,setInterval:noop});
  vm.runInContext(fs.readFileSync(require.resolve('../browser/extension/background.js'),'utf8'),ctx);
  const apply=(...targets)=>ctx.applyRules({targets,healthy:true,enabled:true});
  await apply({domain:'*',blocked:true});
  assert.deepEqual(updates,[3],'Leave browser and extension pages alone');

  const tab=tabs[2], blocked={domain:'example.com',blocked:true};
  tab.url='https://sub.example.com./';
  await apply(blocked);
  assert.deepEqual(updates,[3,3],'A final DNS dot must not bypass the site rule');
  assert.ok(installed.some(r=>r.condition.urlFilter==='||example.com.^'));

  updates.length=0;
  api.tabs.sendMessage=async()=>{tab.url='https://safe.test/'};
  await apply(blocked);
  assert.deepEqual(updates,[],'Do not overwrite a new document in the same tab');
  tab.url='https://example.com/';
  api.tabs.sendMessage=async()=>{tab.pendingUrl='https://safe.test/'};
  await apply(blocked);
  assert.deepEqual(updates,[],'Do not cancel an in-progress navigation');
  delete tab.pendingUrl;
  api.tabs.sendMessage=async()=>{await apply({...blocked,blocked:false})};
  await apply(blocked);
  assert.deepEqual(updates,[],'Ignore stale redirects after the user disables a rule');

  api.tabs.sendMessage=async()=>{};
  tab.url='https://youtu.be./test';
  await apply({domain:'*',blocked:false},{domain:'youtube.com',blocked:true},
              {domain:'safe.googlevideo.com',blocked:false});
  assert.deepEqual(updates,[3]);
  const rule=host=>installed.find(r=>r.condition.urlFilter==='||'+host+'^');
  assert.equal(rule('youtu.be').action.type,'redirect');
  assert.equal(rule('youtu.be.').action.type,'redirect');
  assert.ok(rule('googlevideo.com').priority>installed[0].priority);
  assert.ok(rule('safe.googlevideo.com').priority>rule('googlevideo.com').priority);
  assert.equal(new Set(installed.map(r=>r.id)).size,installed.length);
  console.log('PASS: internal pages, aliases, final dots and navigation or policy changes during a redirect');
})().catch(e=>{console.error(e);process.exitCode=1});
