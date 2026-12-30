// Test both versions of the desktop shell using only a local, in-memory bridge.
const {chromium,webkit}=require('playwright');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const assert=require('node:assert/strict');

async function check(browser,platform){
 const page=await browser.newPage({viewport:{width:390,height:566},reducedMotion:'reduce'});
 const errors=[];
 page.setDefaultTimeout(3000);
 page.on('pageerror',e=>errors.push(e.message));
 await page.route(/^https?:/,route=>{errors.push('unexpected network request');return route.abort()});
 await page.clock.setFixedTime(new Date(2026,11,30,23,48));
 await page.addInitScript(platform=>{
  const now=Date.now()/1000;
  const r={apps:['game'],domains:[],start:'18:00',end:'22:00',days:[0,1,2,3,4,5,6],
   enabled:true,schedules:{},pendingChanges:{},series:true,lastPauseAt:now,pauseUntil:now+900};
  const state=window.fixture={rules:r,platform,locked:true,emergencyAvailable:false,names:{game:'Game'},
   backgroundReady:true,proxyReady:true,systemSites:{connected:true},usage:{seconds:{},browsers:['edge'],seriesBrowsers:['edge']}};
  window.actions=[];
  window.pywebview={api:{call:async (action,payload)=>{
   if(action==='state'){
    state.usage.updated=Date.now()/1000;state.usage.date=localDay();
    return structuredClone(state);
   }
   if(action==='icon')return {};
   actions.push(action);
   const {key}=payload;
   const kind={saveTarget:'save',resetTarget:'reset',removeTarget:'remove',unlock:'unlock'}[action];
   if(kind){
    r.pendingChanges[key||'unlock']={kind,at:now+86400,window:payload.window};
   }else if(action==='cancelChange'){
    delete r.pendingChanges[key];
   }else if(action==='persistLock'){
    if(!state.locked||r.persistentLock||Object.keys(r.pendingChanges).length)throw Error('Invalid migration');
    r.persistentLock=true;
   }else if(action==='addMovies'||action==='addShorts'){
    const id=action==='addMovies'?'movies':'shorts';
    return {draft:{id,keys:['category:'+id]}};
   }else if(action==='commitAddition'){
    r[payload.id]=true;
    Object.assign(r.schedules,payload.windows);
   }else throw Error('unexpected action '+action);
   return {ok:true};
  }}};
 },platform);
 const el=s=>page.locator(s);
 const click=s=>el(s).click();
 const save=()=>click('#editor .head .header-link');
 const shot=async label=>{
  if(process.env.CHECK)await page.screenshot({path:path.join(process.env.CHECK,platform+'-lock-'+label+'.png')});
  assert.deepEqual(await page.evaluate(()=>{
   const active=document.querySelector('.overlay,.screen.on:not([inert])');
   return [...active.querySelectorAll('button,.change-row,#pendingRule')].filter(e=>
    e.offsetWidth&&e.scrollWidth>e.clientWidth+1).map(e=>e.id||e.className);
  }),[],label);
  assert.deepEqual(errors,[]);
 };
 await page.goto(pathToFileURL(path.resolve(__dirname,'../desktop/index.html')).href);
 await el('#emergency').waitFor();
 assert.match(await el('#lockHint').innerText(),/до перезагрузки/);
 await click('#lockAll');
 const persist=page.getByRole('button',{name:'Сохранять после перезагрузки',exact:true});
 await shot('legacy');
 await persist.click();
 assert.match(await el('.lock-page').innerText(),/через 24 часа после запроса/);
 await shot('legacy-confirm');
 await click('.persist-confirm .secondary');
 assert.deepEqual(await page.evaluate(()=>actions),[]);
 assert.equal(await page.evaluate(()=>!!fixture.rules.persistentLock),false);
 await page.evaluate(()=>{fixture.rules.pendingChanges.common={kind:'save',at:Date.now()/1000+60};return refresh()});
 assert.ok(await persist.isHidden());
 await page.evaluate(()=>{delete fixture.rules.pendingChanges.common;return refresh()});
 await persist.click();
 await click('.persist-confirm .primary');
 await el('.persist-confirm').waitFor({state:'hidden'});
 assert.ok(await persist.isHidden());
 assert.deepEqual(await page.evaluate(()=>actions),['persistLock']);
 await page.keyboard.press('Escape');
 assert.match(await el('#lockHint').innerText(),/Правила закреплены/);
 assert.match(await el('#emergency').innerText(),/00:03/);
 await click('#commonRules');
 await el('.time-row input').last().fill('23:30');
 await save();
 await el('#home.on').waitFor();
 assert.equal(await el('#commonHours').innerText(),'18:00–22:00');
 assert.match(await el('#toast').innerText(),/31.*23:48/);
 await click('#commonRules');
 assert.match(await el('#pendingRule').innerText(),/31.*23:48/);
 assert.match(await el('#pendingRule').innerText(),/18:00–23:30/);
 await shot('editor');
 await click('#cancelRule');
 await el('#pendingRule').waitFor({state:'hidden'});
 await save();
 for(const [id,title] of [['movies','Фильмы'],['shorts','Короткие видео']]){
  await click('#homeAdd');
  await page.getByRole('menuitem',{name:'Сайт',exact:true}).click();
  await click('.site-categories [data-kind='+id+']');
  assert.equal(await el('#editorTitle').innerText(),title);
  await click('#budgetSwitch');
  await save();
  await el('#home.on').waitFor();
  assert.deepEqual(await page.evaluate(()=>fixture.rules.domains),[]);
  assert.equal(await page.evaluate(id=>fixture.rules.schedules['category:'+id].backgroundAudio,id),undefined);
  assert.equal(await page.evaluate(id=>fixture.rules.schedules['category:'+id].limitMinutes,id),30);
 }
 await page.evaluate(()=>{fixture.rules.pauseUntil=0;return refresh()});
 assert.match(await el('#emergency').innerText(),/31.*23:48/);
 const shorts=el('.today-row').filter({hasText:'Короткие видео'});
 if(platform==='windows'){
  assert.match(await shorts.innerText(),/Обнови расширение/);
  await page.evaluate(()=>{fixture.usage.shortsBrowsers=['edge'];return refresh()});
  assert.doesNotMatch(await shorts.innerText(),/Обнови расширение/);
 }
 await shorts.click();
 await click('#editor .foot button');
 await el('#pendingRule').waitFor();
 assert.match(await el('#pendingSummary').innerText(),/Общие правила/);
 await click('#editor .back');
 await click('#home .nav-row');
 const movies=el('.target-row').filter({hasText:'Фильмы'});
 await movies.locator('.row-remove').click();await click('.target-menu-remove');
 assert.match(await el('.remove-sheet').innerText(),/24 часа/);
 await click('.remove-sheet .danger');
 await el('.remove-sheet').waitFor({state:'hidden'});
 assert.ok(await movies.isVisible());
 await click('#list .head .header-link');
 await click('#commonRules');
 await el('.time-row input').last().fill('23:00');await save();
 await click('#lockAll');
 await click('.release-lock');
 await el('.release-lock').waitFor({state:'hidden'});
 assert.equal(await el('.change-row').count(),4);
 await shot('pending');
 await page.getByRole('button',{name:'Отменить · Снятие замка'}).click();
 await el('.release-lock').waitFor();
 assert.equal(await el('.change-row').count(),3);
 await page.keyboard.press('Escape');
 await shot('home');
 await page.evaluate(()=>{fixture.locked=false;return refresh()});
 await click('#lockAll');
 assert.match(await el('.lock-page').innerText(),/Перед закреплением/);
 assert.ok(await el('.release-lock').isHidden());
 while(await el('.change-row').count())await el('.change-row button').first().click();
 await el('.lock-page').waitFor({state:'hidden'});
 assert.deepEqual(await page.evaluate(()=>fixture.rules.pendingChanges),{});
 assert.ok(await el('#togglePower').isVisible());
 // A queued change applied elsewhere must not be overwritten by an old editor.
 await click('#commonRules');
 await el('.time-row input').last().fill('20:00');
 const before=await page.evaluate(()=>actions.length);
 await page.evaluate(()=>{fixture.rules.end='23:15';return refresh()});
 assert.match(await el('#editorLockNotice').innerText(),/изменились/);
 assert.ok(await el('.time-row input').last().isDisabled());
 await save();
 assert.equal(await page.evaluate(()=>actions.length),before);
 assert.equal(await el('#commonHours').innerText(),'18:00–23:15');
 assert.deepEqual(errors,[]);
 await page.close();
 console.log('PASS',platform,'persistent lock, delayed changes, cancellation, pause, independent movies and shorts');
}
(async()=>{
 const browser=await (process.env.WEBKIT?webkit.launch():chromium.launch({channel:'chrome'}));
 try{for(const platform of ['mac','windows'])await check(browser,platform)}
 finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
