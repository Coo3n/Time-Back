const assert=require('node:assert/strict');
const {safariPulse}=require('../extension/pulse.js');
const tab={url:'https://www.youtube.com/watch?v=x',active:true,windowId:1,audible:true,mutedInfo:{muted:false}};
let p=safariPulse([tab],{id:1,focused:false,state:'minimized'},['youtube.com']);
assert.equal(p.focused,false);assert.equal(p.tabs[0].audible,true);
p=safariPulse([{...tab,mutedInfo:{muted:true}}],{id:1,focused:true},['youtube.com']);assert.equal(p.tabs[0].audible,false);
p=safariPulse([{...tab,audible:undefined}],{id:1,focused:true},['youtube.com']);assert.equal(p.audioSupported,false);
assert.equal(safariPulse([tab],{id:2,focused:true},['youtube.com']).tabs[0].active,false);
assert.equal(safariPulse([tab],{id:1,focused:true},['other.test']).tabs.length,0);
for(const url of ['https://youtu.be/watch','https://youtube.com./watch','https://r1.googlevideo.com/x']){
  assert.equal(safariPulse([{...tab,url}],{id:1,focused:true},['*','youtube.com']).tabs[0].host,'youtube.com');
}
assert.equal(safariPulse([tab],{id:1},['*']).tabs[0].host,'*');
assert.equal(safariPulse([{...tab,url:'http://127.0.0.1:8876/_timeback/blocked'}],{id:1},['*']).tabs.length,0);
console.log('PASS: Safari pulse activity/audio/mute/capability and domain filtering');
