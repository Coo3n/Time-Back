const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs'),path=require('node:path');
function element(){
 const attrs=new Map(),classes=new Set();
 return {
  value:'',textContent:'',style:{setProperty(){}},hidden:false,disabled:false,
  classList:{contains:x=>classes.has(x),toggle(x,on=!classes.has(x)){if(on)classes.add(x);else classes.delete(x)}},
  setAttribute:(key,value)=>attrs.set(key,value),getAttribute:key=>attrs.get(key),
  toggleAttribute(key,on){if(on)attrs.set(key,'');else attrs.delete(key)},
  append(){},focus(){},scrollIntoView(){},addEventListener(){}
 };
}
const rows=[],switches=Array.from({length:3},element),options=Array.from({length:4},element);
function slot(){
 const fields=new Map(),times=Array.from({length:2},()=>({...element(),matches:s=>s==='input'}));
 const days=Array.from({length:7},()=>({...element(),matches:()=>false}));
 return {...element(),times,days,
  querySelector(s){
   if(s==='[aria-invalid=true]')return null;
   if(s==='input')return times[0];
   if(!fields.has(s))fields.set(s,element());
   return fields.get(s);
  },
  querySelectorAll(s){
   return s==='.time-row input'?times:s==='.days button'?days:s==='input, .days button'?[...times,...days]:[];
  }
 };
}
const ids=new Map([
 ['slots',{...element(),append:row=>rows.push(row),replaceChildren(){rows.length=0}}],
 ['slotTemplate',{content:{firstElementChild:{cloneNode:slot}}}]
]);
const document={
 getElementById(id){if(!ids.has(id))ids.set(id,element());return ids.get(id)},
 querySelector(s){return this.getElementById(s)},
 querySelectorAll(s){
  if(s==='#slots > .slot')return rows;
  if(s==='#editor .switch')return switches;
  if(s==='.budget button')return options;
  return [];
 }
};
const noop=()=>{},ctx=vm.createContext({document,window:{addEventListener:noop},setTimeout:noop,clearTimeout:noop,setInterval:noop,console});vm.runInContext(fs.readFileSync(path.join(__dirname,'../desktop/app.js'),'utf8'),ctx);
let calls=[];ctx.record=(action,payload)=>{calls.push({action,payload});return Promise.resolve({})};vm.runInContext("state={locked:false,rules:{start:'19:00',end:'21:00',days:[0,1],apps:[],domains:['example.com'],schedules:{},scheduleMode:'allow',scheduleEnabled:true,limitMinutes:0},names:{}};drawIcon=()=>({});nativeCall=record;refresh=async()=>{};show=()=>{};toast=()=>{};updateSiteLimitNotice=()=>{};",ctx);
(async()=>{
 vm.runInContext("edit('domain:example.com')",ctx);await vm.runInContext('savePreview()',ctx);assert.equal(calls.length,0,'Opening inherited rule then saving unchanged must not create an override');
 rows[0].times[1].value='22:00';await vm.runInContext('savePreview()',ctx);assert.equal(calls.length,1);assert.equal(calls[0].payload.window.end,'22:00');
 vm.runInContext("edit('domain:example.com');state.locked=true",ctx);rows[0].times[1].value='23:00';await vm.runInContext('savePreview()',ctx);assert.equal(calls.length,2,'Locked editor sends the edit to the policy layer');assert.equal(calls.at(-1).payload.window.end,'23:00');
 rows[0].times[1].value='23:30';
 vm.runInContext('state.locked=false',ctx);ctx.answer=false;vm.runInContext('confirmDialog=async()=>answer',ctx);assert.equal(await vm.runInContext('leaveEditor()',ctx),false,'Cancelling dirty exit keeps editing');
 vm.runInContext("delete state.rules.scheduleMode;state.rules.days=[6,0,1,2,3,4,5];edit('domain:example.com')",ctx);
 assert.deepEqual(rows[0].times.map(t=>t.value),['19:00','21:00']);
 vm.runInContext('toggleSwitch(document.querySelectorAll("#editor .switch")[1])',ctx);
 await vm.runInContext('savePreview()',ctx);
 const value=calls.at(-1).payload.window;
 assert.equal(value.limitMinutes,30);
 assert.equal(value.scheduleMode,undefined);
 assert.equal(value.extraSlots,undefined);
 assert.deepEqual(Array.from(value.days),[6,0,1,2,3,4,5]);
 assert.equal(value.start,'19:00');assert.equal(value.end,'21:00');
 vm.runInContext("state.rules.extraSlots=[{start:'22:00',end:'02:00',days:[6]}];edit('domain:example.com')",ctx);
 assert.equal(rows.length,2);
 rows[1].times[1].value='02:45';
 await vm.runInContext('savePreview()',ctx);
 assert.deepEqual(JSON.parse(JSON.stringify(calls.at(-1).payload.window.extraSlots)),[{start:'22:00',end:'02:45',days:[6]}]);
 console.log('PASS: editor preserves inheritance, saves changes, respects lock and dirty exit');
})().catch(e=>{console.error(e);process.exitCode=1});
