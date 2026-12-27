const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs'),path=require('node:path');
const noop=()=>{},event={addListener:noop};
(async()=>{
 const updates=[];
 const api={action:{setBadgeText:async()=>{},setTitle:async()=>{}},declarativeNetRequest:{getDynamicRules:async()=>[],updateDynamicRules:async()=>{}},tabs:{query:async()=>[{id:1,url:'chrome-extension://timeback/blocked.html'},{id:2,url:'chrome://extensions/'},{id:3,url:'https://example.com/'}],sendMessage:async()=>{},update:async(id,value)=>updates.push(id),onActivated:event,onUpdated:event},windows:{onFocusChanged:event},runtime:{connectNative(){return{onMessage:event,onDisconnect:event,postMessage:noop}},getURL:p=>'chrome-extension://timeback/'+p,onStartup:event,onInstalled:event},alarms:{create:noop,onAlarm:event}};
 const ctx=vm.createContext({chrome:api,navigator:{userAgent:'Chrome/131'},URL,setInterval:noop});
 vm.runInContext(fs.readFileSync(path.join(__dirname,'../browser/extension/background.js'),'utf8'),ctx);
 await vm.runInContext("applyRules({targets:[{domain:'*',blocked:true}],healthy:true})",ctx);
 assert.deepEqual(updates,[3],'Only web pages may be redirected; internal and block pages must stay intact');
 console.log('PASS: wildcard leaves internal pages alone');
})().catch(e=>{console.error(e);process.exitCode=1});
