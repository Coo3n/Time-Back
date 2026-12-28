const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs'),path=require('node:path');
let saved;const noop=()=>{},stub={textContent:'',style:{},hidden:false,classList:{contains:()=>false},getAttribute:()=> 'false'};
const document={querySelector:()=>stub,querySelectorAll:selector=>selector.includes('.time-row')?[{value:'19:00'},{value:'21:00'}]:selector.includes('.days')?[]:selector.includes('.switch')?[stub,stub,stub]:[],getElementById:()=>stub};
const ctx=vm.createContext({document,window:{addEventListener:noop},setTimeout:noop,clearTimeout:noop,setInterval:noop,console,URL});
vm.runInContext(fs.readFileSync(path.join(__dirname,'../desktop/app.js'),'utf8'),ctx);
ctx.capture=payload=>{saved=payload;return Promise.resolve({})};
(async()=>{
vm.runInContext("state={rules:{start:'19:00',end:'21:00',days:[],apps:[],domains:['youtube.com']},names:{}}; current='common'; nativeCall=(action,payload)=>capture(payload); refresh=async()=>{};show=()=>{};",ctx);
await vm.runInContext('savePreview()',ctx);assert.equal(saved.window.backgroundAudio,undefined,'Saving common hours must preserve automatic background audio defaults');console.log('PASS: common save preserves automatic audio default');
assert.equal(saved.window.scheduleEnabled,false);
assert.equal(saved.window.scheduleMode,undefined,'turning off a legacy schedule must keep the original fields');
assert.deepEqual([...saved.window.days],[],'keep an empty allow window when editing the timer');
assert.equal(vm.runInContext("usageIsLive({updated:100},106)",ctx),false,'Expired worker heartbeat must not look connected');
assert.equal(vm.runInContext("usageIsLive({updated:100},102)",ctx),true);
assert.equal(vm.runInContext("usageIsLive({updated:100},99)",ctx),false);
vm.runInContext("state={platform:'mac',rules:{enabled:true,domains:['example.com'],apps:[],schedules:{},start:'00:00',end:'00:00',days:[],scheduleEnabled:true},backgroundReady:true,proxyReady:true,systemSites:{connected:false,tunnelOverride:true,network:{requested:true,running:true,enabled:true,proxyReady:true}}}",ctx);
assert.match(vm.runInContext('siteEnforcementIssue()',ctx),/VPN/);
assert.match(vm.runInContext("statusFor('domain:example.com')",ctx),/VPN/,'Schedule must not look enforced when network bypasses the proxy');
vm.runInContext('state.rules.enabled=false',ctx);
assert.equal(vm.runInContext('siteEnforcementIssue()',ctx),'');
vm.runInContext('state.rules.enabled=true; state.rules.pauseUntil=Date.now()/1000+120',ctx);
assert.equal(vm.runInContext('siteEnforcementIssue()',ctx),'');
vm.runInContext('state.rules.pauseUntil=0; state.systemSites.network.requested=false',ctx);
assert.doesNotMatch(vm.runInContext('siteEnforcementIssue()',ctx),/VPN/);
vm.runInContext('state.systemSites.network.requested=true;state.systemSites.network.running=false',ctx);
assert.doesNotMatch(vm.runInContext('siteEnforcementIssue()',ctx),/VPN/);
vm.runInContext('state.systemSites={connected:true}',ctx);
assert.equal(vm.runInContext('siteEnforcementIssue()',ctx),'');
vm.runInContext('state.proxyReady=false',ctx);
assert.equal(vm.runInContext('siteEnforcementIssue()',ctx),'Нет связи с блокировкой сайтов');
vm.runInContext('state.rules.domains=[]',ctx);
assert.equal(vm.runInContext('siteEnforcementIssue()',ctx),'','App-only rules are not affected by a site proxy');

assert.equal(vm.runInContext("addKind('site')",ctx),'site');
assert.equal(vm.runInContext("addKind('app')",ctx),'app');
assert.equal(vm.runInContext("addKind('all')",ctx),'choice');

assert.equal(vm.runInContext("nativeTimeout('pickApps')",ctx),null,'Human file selection has no request timeout');
assert.equal(vm.runInContext("nativeTimeout('state')",ctx),15000);
vm.runInContext("state={systemSites:{connected:true},backgroundReady:true,proxyReady:true}",ctx);
assert.equal(vm.runInContext('siteFilter().ready',ctx),true);
vm.runInContext('state.proxyReady=false',ctx);
assert.equal(vm.runInContext('siteFilter().action',ctx),'restartService','Configured proxy without a live worker must offer recovery');
vm.runInContext("state.proxyReady=true;state.systemSites.network={error:'Disconnected'}",ctx);
assert.equal(vm.runInContext('siteFilter().action',ctx),'connectSites','Network error cannot hide recovery action');
})().catch(e=>{console.error(e);process.exitCode=1});

for(const value of ['example.com','https://example.com/watch?v=1','*.example.com','*','https://пример.рф']) assert.equal(vm.runInContext('siteInputError('+JSON.stringify(value)+')',ctx),'',value);
for(const value of ['не сайт','example','https://','ftp://example.com','https://user:pass@example.com','https://example.com:443','a..com','foo.*.com']) assert.notEqual(vm.runInContext('siteInputError('+JSON.stringify(value)+')',ctx),'',value);
