const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs');
const noop=()=>{};
const ctx=vm.createContext({document:{querySelector:()=>({})},window:{addEventListener:noop},setInterval:noop});
vm.runInContext(fs.readFileSync(require.resolve('../desktop/app.js'),'utf8'),ctx);
const week=[0,1,2,3,4,5,6];
const slot=(start,end,days=week)=>({start,end,days});
function check(name,first,...extraSlots){
 const source={...first,extraSlots,scheduleEnabled:true,scheduleMode:'block'};
 const before=structuredClone(source);
 const slots=JSON.parse(JSON.stringify(ctx.accessHours(source)));
 assert.deepEqual(source,before,name+' mutated source');
 assert.equal(new Set(slots.map(s=>s.start+s.end)).size,slots.length,name+' duplicate intervals');
 for(const s of slots){
  for(const time of [s.start,s.end])assert.match(time,/^(?:[01]\d|2[0-3]):[0-5]\d$/);
  assert.notEqual(s.start,s.end);
  assert.ok(s.days.length&&s.days.every(day=>week.includes(day)));
 }
 const display={...(slots[0]||slot('00:00','12:00',[])),extraSlots:slots.slice(1),scheduleEnabled:true,scheduleMode:'allow'};
 for(let i=0;i<10080;i++){
  const now=new Date(2026,0,5,0,i);
  assert.equal(ctx.scheduleAllows(display,now),ctx.scheduleAllows(source,now),name+' minute '+i);
 }
 return slots;
}
assert.equal(ctx.scheduleSummary({...slot('19:00','00:30'),extraSlots:[],scheduleEnabled:true}),'Доступ · 19:00–00:30');
assert.deepEqual(check('nightly',slot('19:00','00:30')),[slot('00:30','19:00')]);
assert.deepEqual(check('daytime',slot('07:00','22:00')),[slot('22:00','07:00')]);
check('week boundary',slot('23:59','00:01',[6]));
check('midnight',slot('12:00','00:00',[0,1,5,6]),slot('00:00','03:00',[2,4]));
check('overlap',slot('23:00','04:00',[6,0,2]),slot('01:00','07:00',[0,2]),slot('04:00','05:00',[1,3]));
check('full days',slot('00:00','12:00',[0,6]),slot('12:00','00:00',[0,6]));
assert.deepEqual(check('always closed',slot('00:00','12:00'),slot('12:00','00:00')),[]);
const night={...slot('18:15','03:30',[0,1,2,3,4]),scheduleEnabled:true,scheduleMode:'allow'};
assert.equal(ctx.scheduleSummary(night),'Доступ · 18:15–03:30');
assert.equal(ctx.scheduleAllows(night,new Date(2026,11,26,3,29)),true);
assert.equal(ctx.scheduleAllows(night,new Date(2026,11,26,3,30)),false);
assert.equal(ctx.scheduleAllows(night,new Date(2026,11,26,18,15)),false);
const stamp=i=>'0'+Math.floor(i/60)+':'+String(i%60).padStart(2,'0');
const many=Array.from({length:64},(_,i)=>slot(stamp(2*i+1),stamp(2*i+2)));
assert.equal(check('64 legacy blocks',...many).length,64);
check('long legacy schedule',...many.map(s=>({...s,days:[0]})));
console.log('PASS: weekly access windows, old block rules, day rollover, overlaps and long schedules');
