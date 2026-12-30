// Local-only mock of the macOS and Windows bridges. Run with WEBKIT=1 for WebKit.
const {chromium,webkit}=require('playwright');
const {pathToFileURL}=require('node:url');
const path=require('node:path');
const assert=require('node:assert/strict');
(async()=>{
 const wk=!!process.env.WEBKIT;
 const browser=await (wk?webkit.launch():chromium.launch({channel:'chrome'}));
 try{
  for(const platform of ['mac','windows']){
   const p=await browser.newPage({viewport:{width:390,height:566},reducedMotion:'reduce'});
   const errors=[];
   p.setDefaultTimeout(3000);
   p.on('pageerror',error=>errors.push(error.message));
   await p.route(/^https?:/,route=>{errors.push('unexpected network request');return route.abort()});
   await p.addInitScript(platform=>{
    const key='category:series';
    const r={apps:[],domains:[],schedules:{},enabled:false,scheduleEnabled:true,start:'18:00',end:'22:00',days:[0,1,2,3,4,5,6],limitMinutes:0};
    const s=window.testState={platform,rules:r,names:{},locked:false,backgroundReady:true,proxyReady:false,
     systemSites:{connected:false,browserStatus:{}},usage:{seconds:{[key]:120},browsers:[],reasons:{},seriesBrowsers:[]}};
    window.actions=[];
    window.pywebview={api:{call:async(action,payload)=>{
     if(action==='state'){
      s.usage.updated=Date.now()/1000;s.usage.date=localDay();return structuredClone(s);
     }
     actions.push(action);
     if(action==='catalog')return {items:cinemaSites.map(id=>({name:id,id}))};
     if(action==='addSite'){
      if(payload.value==='declined.test')return {error:'Сайт уже в списке'};
      r.domains.push(payload.value);
     }
     if(action==='addPreset')r.domains.push(...payload.ids);
     if(action==='pickApps'){r.apps.push('game');s.names.game='Game'}
     if(action==='addSeries'){
      if(s.locked)return {draft:{id:'draft',keys:[key],names:{[key]:'Сериалы на любых сайтах'}}};
      r.series=true;
     }
     if(action==='toggle')r.enabled=payload.enabled;
     if(action==='saveTarget')r.schedules[payload.key]=payload.window;
     if(action==='resetTarget')delete r.schedules[payload.key];
     if(action==='removeTarget'&&payload.key===key)r.series=false;
     if(action==='commitAddition'&&payload.id==='draft'){
      r.series=true;
      Object.assign(r.schedules,payload.windows);
     }
     return {ok:true};
    }}};
   },platform);
   const shot=async label=>{
    if(process.env.CHECK){
     await p.mouse.move(8,7);
     await p.screenshot({path:path.join(process.env.CHECK,(wk?'wk-':'')+platform+'-'+label+'.png')});
    }
    assert.deepEqual(await p.evaluate(()=>{
     const root=document.querySelector('[role=menu],.overlay')||document.querySelector('.screen.on');
     return [...root.querySelectorAll('button,.today-label,.preset-copy strong')].filter(el=>{
      const r=el.getBoundingClientRect();
      if(!r.width||!r.height)return false;
      if(r.left<-.5||r.right>innerWidth+.5||el.scrollWidth>el.clientWidth+1)return true;
      if(root.matches('[role=menu]')&&(r.bottom>innerHeight||r.top<0))return true;
      if(!el.matches('button:enabled'))return false;
      const x=r.left+r.width/2,y=r.top+r.height/2;
      for(let node=el.parentElement;node;node=node.parentElement){
       if(!/auto|scroll/.test(getComputedStyle(node).overflowY))continue;
       const box=node.getBoundingClientRect();
       if(y<box.top||y>box.bottom)return false;
      }
      return !el.contains(document.elementFromPoint(x,y));
     }).map(el=>el.className||el.id);
    }),[],label);
    assert.deepEqual(errors,[]);
   };
   const click=selector=>p.locator(selector).click();
   const label=()=>p.locator('.today-label').innerText();
   const picker=p.getByRole('dialog',{name:'Добавить сайт',exact:true});
   const address=picker.getByRole('textbox',{name:'Адрес сайта',exact:true});
   const cinema=picker.locator('[data-kind=cinema]');
   const series=picker.locator('[data-kind=series]');
   const openSites=async(capture=false)=>{
    await click('#homeAdd');
    assert.deepEqual(await p.getByRole('menuitem').allInnerTexts(),['Приложение','Сайт']);
    if(capture)await shot('menu');
    await p.getByRole('menuitem',{name:'Сайт',exact:true}).click();
    assert.ok(await address.evaluate(e=>document.activeElement===e));
    assert.ok(await picker.locator('.primary').isDisabled());
    assert.match(await series.innerText(),/Сериалы/);
    assert.match(await cinema.innerText(),/Онлайн-кинотеатры/);
    const kinds=await picker.locator('.site-categories button').evaluateAll(rows=>rows.map(b=>b.dataset.kind));
    assert.deepEqual(kinds.sort(),['all','cinema','gaming','movies','news','series','shopping','shorts','social','streams','video']);
   };
   await p.goto(pathToFileURL(path.resolve(__dirname,'../desktop/index.html')).href);
   await openSites(true);
   await shot('site-picker');
   await series.click();
   await p.locator('#editor.on').waitFor();
   assert.equal(await p.locator('#editorTitle').innerText(),'Сериалы');
   assert.equal(await p.locator('#siteLimitNotice').isVisible(),true);
   assert.equal(await p.locator('#audioPanel').isVisible(),false);
   await shot('editor');
   await click('#budgetSwitch');
   assert.equal(await p.locator('#audioPanel').isVisible(),false);
   await shot('timer');
   await click('#budgetPanel button:last-child');
   await p.locator('.input-sheet input').waitFor();
   assert.ok(await p.locator('.input-sheet input').evaluate(e=>e===document.activeElement));
   await shot('minutes');
   await p.keyboard.press('Escape');
   await click('#editor .head .header-link');
   assert.deepEqual(await p.evaluate(()=>actions),['addSeries','saveTarget']);
   assert.equal(await p.evaluate(()=>testState.rules.schedules['category:series'].backgroundAudio),undefined);
   assert.equal(await label(),'Выключено');
   await click('#togglePower');
   assert.deepEqual(await p.evaluate(()=>actions),['addSeries','saveTarget','toggle']);
   assert.equal(await p.locator('#homeNotice').isVisible(),false);
   if(platform==='mac'){
    await p.evaluate(()=>{testState.systemSites.browserStatus={Safari:'denied'};return refresh()});
    assert.equal(await label(),'Нет доступа к вкладкам');
   }else{
    assert.equal(await label(),'Нужно расширение');
    await p.evaluate(()=>{testState.usage.browsers=['edge'];return refresh()});
    assert.equal(await label(),'Обнови расширение');
   }
   await shot('needs-access');
   await click('.today-row');
   await click('#siteLimitNotice button');
   assert.equal(await p.locator('#editor').evaluate(e=>e.inert),true);
   await shot('browsers');
   assert.match(await p.locator('.counter-page').innerText(),platform==='mac'?/Нет доступа/:/Обнови расширение/);
   await p.keyboard.press('Escape');
   assert.ok(await p.locator('#siteLimitNotice button').evaluate(e=>e===document.activeElement&&!e.closest('[inert]')));
   await p.evaluate(()=>{
    const s=testState;
    if(s.platform==='mac'){s.systemSites.browserStatus={Safari:'ok'};s.usage.tabAccess={safari:'ok'}}
    else{s.usage.seriesBrowsers=['edge']}
    s.usage.reasons={'category:series':'tab'};
    s.rules.schedules['category:series'].scheduleEnabled=false;
    return refresh();
   });
   await click('#editor .back');
   assert.equal(await label(),'Активная вкладка');
   assert.equal(await p.locator('.today-value').innerText(),'28:00');
   await shot('home');
   await openSites();
   assert.match(await series.innerText(),/В списке/);
   await series.click();
   assert.equal(await p.evaluate(()=>actions.filter(a=>a==='addSeries').length),1);
   await click('#editor .foot button');
   await click('#editor .back');
   await click('#home .nav-row');
   await click('[data-filter=site]');
   await p.locator('#searchInput').fill('сериал');
   assert.equal(await p.locator('.target-row').count(),1);
   await shot('search');
   await click('.row-remove');await shot('actions');
   await click('.target-menu-remove');await shot('remove');
   await click('.remove-sheet .danger');
   assert.equal(await p.evaluate(()=>testState.rules.series),false);
   await click('[data-filter=all]');
   await click('.preset-trigger');
   await shot('presets');
   const last=p.locator('#presets .preset-row').last();
   await last.focus();
   assert.ok(await last.evaluate(e=>{
    const r=e.getBoundingClientRect();
    return document.activeElement===e&&e.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2));
   }),'last preset reachable by keyboard');
   await click('#presets .back');
   await click('#list .head .header-link');
   await openSites();
   await address.fill('sample.test');
   await cinema.click();
   const group=p.getByRole('dialog',{name:'Онлайн-кинотеатры'});
   const boxes=group.getByRole('checkbox');
   await boxes.last().waitFor();
   assert.equal(await boxes.count(),10);
   assert.ok(await group.locator('.items').evaluate(e=>e.scrollHeight<=e.clientHeight+1),'cinema choices fit');
   await shot('cinema');
   await click('.overlay .secondary');
   assert.equal(await address.inputValue(),'sample.test');
   assert.ok(await cinema.evaluate(e=>e===document.activeElement));
   await address.fill('declined.test');
   await address.press('Enter');
   await picker.getByRole('alert').waitFor();
   assert.equal(await address.inputValue(),'declined.test');
   assert.ok(await address.evaluate(e=>document.activeElement===e&&e.getAttribute('aria-invalid')==='true'));
   assert.deepEqual(await p.evaluate(()=>testState.rules.domains),[]);
   await address.fill('sample.test');
   await address.press('Enter');
   await picker.waitFor({state:'hidden'});
   assert.deepEqual(await p.evaluate(()=>testState.rules.domains),['sample.test']);
   assert.equal(await p.evaluate(()=>actions.filter(a=>a==='addSite').length),2,'one failed request and one retry');
   await p.evaluate(()=>{testState.systemSites.connected=testState.proxyReady=true;return refresh()});
   if(platform==='windows'){
    await openSites();await cinema.click();
    for(const box of (await boxes.all()).slice(1))await box.uncheck();
    await click('.overlay .primary');
    assert.deepEqual(await p.evaluate(()=>testState.rules.domains),['sample.test','kinopoisk.ru']);
    await click('#homeAdd');
    await p.getByRole('menuitem',{name:'Приложение',exact:true}).click();
    await p.locator('.today-row').filter({hasText:'Game'}).waitFor();
    assert.equal(await p.evaluate(()=>actions.filter(a=>a==='pickApps').length),1);
   }
   await p.evaluate(()=>{testState.locked=true;return refresh()});
   {
    const before=await p.evaluate(()=>testState.rules.domains);
    await openSites();await series.click();
    assert.equal(await p.evaluate(()=>testState.rules.series),false);
    assert.equal(await p.locator('#editor .head .header-link').innerText(),'Закрепить');
    await click('#budgetSwitch');
    await click('.budget button:first-child');
    await click('#editor .head .header-link');
    assert.equal(await p.evaluate(()=>testState.rules.schedules['category:series'].limitMinutes),15);
    assert.deepEqual(await p.evaluate(()=>testState.rules.domains),before);
    assert.equal(await p.evaluate(()=>actions.includes('addPreset')),platform==='windows');
    await click('.today-row:has(.category-mark)');
    assert.ok(await p.locator('#budgetSwitch').isEnabled());
   }
   assert.deepEqual(errors,[]);
   await p.close();
   console.log('PASS',platform,'two-item menu, site address, series rule, editor, timer, permission, browser capability, cinema, locking');
  }
 }finally{await browser.close()}
})().catch(error=>{console.error(error);process.exitCode=1});
