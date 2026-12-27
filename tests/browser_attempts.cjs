const assert = require('node:assert/strict'), vm = require('node:vm'), fs = require('node:fs');
const source = fs.readFileSync(require.resolve('../browser/extension/background.js'), 'utf8');
const blocked = fs.readFileSync(require.resolve('../browser/extension/blocked.js'), 'utf8');
const silent = {addListener(){}};
const settle = () => new Promise(resolve=>setImmediate(resolve));

(async()=>{
  let handler, ruleset;
  const messages = [];
  const tab = {id:42,active:true,windowId:1,url:'about:blank'};
  const win = {id:1,state:'normal',focused:true};
  const api = {
    action:{setBadgeText:async()=>{},setTitle:async()=>{}},
    declarativeNetRequest:{getDynamicRules:async()=>[],updateDynamicRules:async data=>{ruleset=data.addRules}},
    tabs:{query:async()=>[tab],onActivated:silent,onUpdated:silent},
    windows:{getLastFocused:async()=>win,onFocusChanged:silent},
    runtime:{id:'fixture',getURL:p=>'chrome-extension://fixture/'+p,
             connectNative:()=>({onMessage:silent,onDisconnect:silent,postMessage:m=>messages.push(m)}),
             onMessage:{addListener(cb){handler=cb}},onStartup:silent,onInstalled:silent},
    alarms:{create(){},onAlarm:silent}
  };
  const ctx=vm.createContext({chrome:api,navigator:{userAgent:'Chrome/131'},URL,setInterval(){}});
  vm.runInContext(source,ctx);
  const ack = () => vm.runInContext("applyRules({targets:[{domain:'*',blocked:true}],healthy:true})",ctx);
  await ack();
  const url=ruleset[0].action.redirect.url;
  assert.ok(new RegExp(ruleset[1].condition.regexFilter).test('http://127.0.0.1:8876/_timeback/blocked?at=0'));
  assert.doesNotMatch(url,/example|private/);
  const navigate = async (type='navigate',visible=true,destination=url) => {
    tab.url=destination;
    const location=new URL(destination);
    const window={};window.top=window;
    const page=vm.createContext({
      window,location,URLSearchParams,performance:{getEntriesByType:()=>[{type}]},
      chrome:{runtime:{id:'fixture',sendMessage:async m=>handler(m,{id:'fixture',frameId:0,tab,url:destination})}},
      history:{replaceState(){}},setInterval(){},
      document:{visibilityState:visible?'visible':'hidden',documentElement:{dataset:{}},addEventListener(){},querySelector:()=>({})}
    });
    vm.runInContext(blocked,page);
    await settle();await ack();await settle();
  };
  const attempts = () => messages.filter(m=>m.siteAttempt);
  await navigate('reload');
  await navigate('back_forward');
  await navigate('navigate',false);
  await navigate('navigate',true,api.runtime.getURL('blocked.html'));
  win.focused=false;
  await navigate();
  win.focused=true;tab.active=false;
  await navigate();
  assert.equal(attempts().length,0);
  tab.active=true;
  await navigate();
  await vm.runInContext('pulse()',ctx);
  assert.equal(attempts().length,1);
  assert.equal(typeof attempts()[0].siteAttempt,'number');
  assert.equal(attempts()[0].tabs.length,0);
  console.log('PASS: navigation only, no reload/history/background/timer or repeated attempt');
})().catch(err=>{console.error(err);process.exitCode=1});
