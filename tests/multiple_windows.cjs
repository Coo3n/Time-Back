// Isolated bridge fixtures for the desktop editors. WEBKIT=1 switches engines.
const {chromium,webkit}=require('playwright');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const assert=require('node:assert/strict');

function installBridge(platform){
 const rules={start:'08:00',end:'09:00',days:[0,2,4],enabled:true,scheduleEnabled:true,
  scheduleMode:'allow',limitMinutes:0,apps:['game'],domains:['sample.test'],schedules:{}};
 const s=window.testState={platform,rules,locked:false,emergencyAvailable:true,names:{game:'Game'},
  backgroundReady:true,proxyReady:true,systemSites:{connected:true},usage:{seconds:{},browsers:['chrome']}};
 window.writes=[];
 window.pywebview={api:{call:async (action,payload)=>{
  if(action==='state'){
   s.usage.updated=Date.now()/1000;s.usage.date=localDay();
   return structuredClone(s);
  }
  if(action==='icon')return {};
  writes.push({action,payload:structuredClone(payload)});
  if(action==='saveTarget'){
   if(payload.key==='common')Object.assign(rules,structuredClone(payload.window));
   else rules.schedules[payload.key]=structuredClone(payload.window);
  }else if(action==='lock')s.locked=true;
  else if(action==='addSeries')return {draft:{id:'series',keys:['category:series']}};
  else if(action==='commitAddition'){
   rules.series=true;
   Object.assign(rules.schedules,structuredClone(payload.windows));
  }
  return {};
 }}};
}

async function verify(browser,platform){
 const p=await browser.newPage({viewport:{width:390,height:566},reducedMotion:'reduce'});
 p.setDefaultTimeout(3200);
 const errors=[];
 p.on('pageerror',error=>errors.push(error.message));
 await p.route(/^https?:/,route=>{errors.push('unexpected request');return route.abort()});
 await p.addInitScript(installBridge,platform);
 const clock=(day,hour,minute=0)=>p.clock.setFixedTime(new Date(2026,0,day,hour,minute));
 await clock(5,8,15); // Monday.
 await p.goto(pathToFileURL(process.env.TEST_HTML||path.resolve(__dirname,'../desktop/index.html')).href);
 const common=p.locator('#commonRules'),game=p.locator('.today-row').filter({hasText:'Game'});
 const slots=p.locator('#slots>.slot'),add=p.locator('#addSlot'),save=p.locator('#editor .head .header-link');
 const snapshot=()=>p.evaluate(()=>testState.rules);
 const writes=()=>p.evaluate(()=>window.writes);
 const finish=async()=>{await save.click();await p.locator('#home.on').waitFor()};
 const read=()=>slots.evaluateAll(nodes=>nodes.map(node=>{
  const [start,end]=Array.from(node.querySelectorAll('input'),input=>input.value);
  const days=[...node.querySelectorAll('.days button')].flatMap((b,i)=>b.getAttribute('aria-pressed')==='true'?[i]:[]);
  return {start,end,days};
 }));
 const set=async (index,slot)=>{
  const card=slots.nth(index),inputs=card.locator('input'),days=card.locator('.days button');
  await inputs.first().fill(slot.start);await inputs.last().fill(slot.end);
  for(let i=0;i<7;i++){
   const day=days.nth(i);
   if(await day.getAttribute('aria-pressed')!==String(slot.days.includes(i)))await day.click();
  }
 };
 const shot=async label=>{
  assert.deepEqual(errors,[]);
  assert.equal(await p.locator('.screen.on').evaluate(e=>e.scrollWidth<=e.clientWidth+1),true,label+' overflows');
  if(process.env.CHECK)await p.screenshot({path:path.join(process.env.CHECK,platform+'-windows-'+label+'.png')});
 };
 const morning={start:'08:00',end:'09:00',days:[0,2,4]};
 const night={start:'22:15',end:'01:30',days:[4,6]};
 const afternoon={start:'13:10',end:'14:30',days:[1,3]};
 await common.click();
 assert.deepEqual(await read(),[morning]);
 assert.ok(await slots.first().locator('.slot-remove').isHidden());
 await add.click();
 await set(1,night);
 assert.deepEqual(await read(),[morning,night]);
 assert.match(await slots.last().locator('.slot-note').innerText(),/01:30/);
 await shot('overnight');
 // An invalid second interval must not be silently dropped on save.
 await slots.last().locator('input').last().fill(night.start);
 await save.click();
 assert.deepEqual(await writes(),[]);
 assert.ok(await slots.last().locator('.slot-note').isVisible());
 await shot('invalid');
 await slots.last().locator('input').last().fill(night.end);
 await finish();
 const stored=await snapshot();
 assert.equal(stored.scheduleMode,'allow');
 assert.deepEqual(stored.extraSlots,[night]);
 assert.deepEqual(stored.days,morning.days);
 assert.match(await p.locator('#commonTitle').innerText(),/2 окна/);
 assert.equal(await p.locator('#commonHours').innerText(),'08:00–09:00');
 await shot('current');
 await clock(5,1,29);
 await p.evaluate(()=>refresh());
 assert.equal(await p.locator('#commonHours').innerText(),'22:15–01:30');
 assert.match(await p.locator('#commonDays').innerText(),/Сейчас открыто/);
 await clock(5,1,30);
 await p.evaluate(()=>refresh());
 assert.equal(await p.locator('#commonHours').innerText(),'08:00–09:00');
 assert.match(await p.locator('#commonDays').innerText(),/Сегодня/);
 await clock(6,23);
 await p.evaluate(()=>refresh());
 assert.match(await p.locator('#commonDays').innerText(),/Завтра/);
 await shot('upcoming');
 await common.click();
 assert.deepEqual(await read(),[morning,night]);
 await finish();
 assert.equal((await writes()).length,1,'unchanged common schedule should not be rewritten');

 // Editing inherited hours creates an independent personal rule, including day sets.
 await game.click();
 assert.deepEqual(await read(),[morning,night]);
 await add.click();await set(2,afternoon);
 await slots.first().locator('.slot-remove').click();
 assert.deepEqual(await read(),[night,afternoon]);
 assert.equal(await slots.first().locator('.slot-label').innerText(),'Окно 1');
 await shot('renumbered');
 await finish();
 const personal=(await snapshot()).schedules['app:game'];
 assert.equal(personal.start,night.start);
 assert.deepEqual(personal.days,night.days);
 assert.deepEqual(personal.extraSlots,[afternoon]);
 assert.deepEqual((await snapshot()).extraSlots,[night]);
 await game.click();
 assert.deepEqual(await read(),[night,afternoon]);
 await slots.last().locator('.slot-remove').click();
 assert.deepEqual(await read(),[night]);
 assert.ok(await slots.first().locator('.slot-remove').isHidden());
 await finish();
 assert.deepEqual((await snapshot()).schedules['app:game'].extraSlots,[]);

 // Overlaps stay individually editable; reaching the limit never discards a row.
 const site=p.locator('.today-row').filter({hasText:'sample.test'});
 await site.click();
 await add.click();
 await set(2,{start:'08:15',end:'09:45',days:[0]});
 assert.match(await p.locator('#slotsNote').innerText(),/Пересекающиеся/);
 for(let i=3;i<8;i++)await add.click();
 const eight=await read();
 assert.equal(eight.length,8);
 assert.ok(await add.isHidden());
 assert.match(await p.locator('#slotsNote').innerText(),/8 окон/);
 await shot('eight');
 await finish();
 await site.click();
 assert.deepEqual(await read(),eight);
 await slots.nth(4).locator('.slot-remove').click();
 assert.ok(await add.isEnabled()&&await add.isVisible());
 assert.deepEqual(await read(),eight.filter((_,index)=>index!==4));
 await finish();
 assert.equal((await snapshot()).schedules['domain:sample.test'].extraSlots.length,6);

 // Pre-existing block schedules expose equivalent access windows for editing.
 const old={start:'09:00',end:'12:00',days:[0,1,2,3,4,5,6],scheduleMode:'block',scheduleEnabled:true,
  extraSlots:[{start:'14:00',end:'17:00',days:[0,1,2,3,4,5,6]}],limitMinutes:0,backgroundAudio:false};
 await p.evaluate(async value=>{testState.rules.schedules['app:game']=value;await refresh()},old);
 await game.click();
 const converted=await read();
 assert.deepEqual(converted.map(x=>x.start+'-'+x.end).sort(),['12:00-14:00','17:00-09:00']);
 await finish();
 assert.deepEqual((await snapshot()).schedules['app:game'],old,'opening must preserve old exclusions');
 await game.click();
 await slots.first().locator('input').last().fill('13:30');
 await finish();
 const revised=(await snapshot()).schedules['app:game'];
 assert.equal(revised.scheduleMode,'allow');
 assert.equal(revised.end,'13:30');
 assert.deepEqual(revised.extraSlots,[converted[1]]);

 await p.locator('#lockAll').click();
 await p.locator('.input-sheet .primary').click();
 await p.locator('#emergency').waitFor();
 const beforeLock=await snapshot(),count=(await writes()).length;
 for(const row of [common,game]){
  await row.click();
  assert.equal(await slots.count(),2);
  assert.ok(await add.isHidden());
  assert.equal(await slots.locator('.slot-remove:visible,input:enabled,.days button:enabled').count(),0);
  await finish();
 }
 assert.equal((await writes()).length,count);
 if(platform==='mac'){
  await p.locator('#homeAdd').click();
  await p.getByRole('menuitem',{name:'Сайт',exact:true}).click();
  await p.locator('.site-picker .series-choice').click();
  assert.deepEqual(await read(),[morning,night]);
  await add.click();await set(2,afternoon);
  assert.deepEqual(await snapshot(),beforeLock,'editing a draft must not affect live rules');
  await shot('locked-draft');
  await finish();
  const last=(await writes()).at(-1);
  assert.equal(last.action,'commitAddition');
  assert.deepEqual(Object.keys(last.payload.windows),['category:series']);
  assert.deepEqual(last.payload.windows['category:series'].extraSlots,[night,afternoon]);
  assert.deepEqual((await snapshot()).schedules['app:game'],revised);
  await p.locator('.today-row').filter({hasText:'Сериалы'}).click();
  assert.deepEqual(await read(),[morning,night,afternoon]);
  assert.ok(await add.isHidden());
  assert.equal(await slots.locator('input:enabled,.days button:enabled,.slot-remove:visible').count(),0);
  await finish();
 }else assert.ok(await p.locator('#homeAdd').isDisabled());
 assert.deepEqual(errors,[]);
 await p.close();
 console.log('PASS',platform,'multiple windows, week rollover, edits, delete, legacy hours and locking');
}

(async()=>{
 const browser=await (process.env.WEBKIT?webkit.launch():chromium.launch({channel:'chrome'}));
 try{for(const platform of ['mac','windows'])await verify(browser,platform)}
 finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
