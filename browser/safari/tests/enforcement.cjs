const assert=require('node:assert/strict');
const {safariBlockedTarget, enforceSafariResponse}=require('../extension/enforcement.js');
const rules=[{domain:'*',blocked:true},{domain:'allowed.test',blocked:false},{domain:'video.test',blocked:true}];
assert.equal(safariBlockedTarget('safari-extension://id/blocked.html',rules),null);
assert.equal(safariBlockedTarget('about:blank',rules),null);
assert.equal(safariBlockedTarget('file:///tmp/test.html',rules),null);
assert.equal(safariBlockedTarget('https://sub.allowed.test/path',rules),null);
assert.equal(safariBlockedTarget('https://video.test/x',rules).domain,'video.test');
(async()=>{
 let calls=[],queries=0;
 const api={tabs:{query:async()=>{queries++;return [{id:1,url:'https://video.test'},{id:2,url:'https://sub.allowed.test'},{id:3,url:'safari-extension://id/blocked.html'},{id:4,url:'https://other.test'}]},
 sendMessage:async(id,msg)=>{calls.push(['pause',id,msg.type]);if(id===4)throw Error('content script unavailable')},update:async(id,opts)=>{calls.push(['navigate',id,opts.url])}},runtime:{getURL:p=>'safari-extension://id/'+p}};
 await enforceSafariResponse(api,{healthy:false,targets:rules});assert.equal(queries,0);assert.deepEqual(calls,[]);
 await enforceSafariResponse(api,{healthy:true,targets:rules});assert.deepEqual(calls.map(c=>c.slice(0,2)),[['pause',1],['navigate',1],['pause',4],['navigate',4]]);
 calls=[];await enforceSafariResponse(api,{healthy:true,targets:[{domain:'video.test',blocked:false}]});assert.deepEqual(calls,[]);
 console.log('PASS: Safari pauses/unloads matching blocked pages, preserves internal/allowed pages, ignores stale worker');
})().catch(e=>{console.error(e);process.exitCode=1});
