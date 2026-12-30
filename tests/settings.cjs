// The two shells expose different commands. Exercise both without touching
// the system proxy, app preferences, browser profiles or window manager.
const {chromium,webkit}=require('playwright');
const assert=require('node:assert/strict');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const wk=!!process.env.WEBKIT;
const file=pathToFileURL(process.env.TEST_HTML||path.join(__dirname,'../desktop/index.html')).href;

async function check(browser, platform) {
  const mac=platform==='mac', faults=[];
  const p=await browser.newPage({viewport:{width:390,height:566},reducedMotion:'no-preference'});
  p.setDefaultTimeout(3000);
  p.on('pageerror',err=>faults.push(err.message));
  await p.route(/^https?:/,r=>r.abort());
  await p.addInitScript(platform=>{
    const mac=platform==='mac';
    const s=window.fixture={platform,backgroundReady:true,proxyReady:true,locked:false,names:{},
      systemSites:{connected:true,canDisconnect:true},emergencyAvailable:true,
      rules:{start:'17:45',end:'02:30',days:[0,1,2,3,4],enabled:true,apps:[],domains:['youtube.com'],schedules:{}},
      usage:{seconds:{},browsers:['chrome'],audioBrowsers:['chrome'],tabAccess:{}}};
    if(mac)s.rules.vpnGuard=true;
    window.calls=[];
    function handle(action,payload) {
      if(action==='state'){
        s.usage.date=localDay();s.usage.updated=Date.now()/1000;
        return structuredClone(s);
      }
      if(action==='icon')return {};
      calls.push(action);
      if(action==='restartService')s.backgroundReady=s.proxyReady=true;
      else if(action==='connectSites')s.systemSites={connected:true,canDisconnect:true};
      else if(action==='disconnectSites'&&!s.locked)s.systemSites={connected:false,canDisconnect:false};
      else if(action==='toggle'&&!s.locked)s.rules.enabled=payload.enabled;
      else if(mac&&action==='vpnGuard'&&(!s.locked||payload.enabled))s.rules.vpnGuard=payload.enabled;
      else if(action==='lock'){s.locked=s.rules.enabled=s.rules.persistentLock=true}
      else if(mac&&['automationSettings','requestSafariAccess','approveNetwork'].includes(action))return {};
      else if(!['browserSetup','close','minimize'].includes(action))throw Error('Unsupported: '+action);
      return {ok:true};
    }
    if(mac)window.webkit={messageHandlers:{timeback:{postMessage({action,payload,id}){
      queueMicrotask(()=>nativeResponse(id,handle(action,payload)));
    }}}};
    else window.pywebview={api:{call:async (action,payload)=>handle(action,payload)}};
  },platform);
  const el=q=>p.locator(q);
  const row=key=>el('[data-connection="'+key+'"]');
  const menu=el('.settings-home'),overlay=el('.settings-page');
  const gear=el('#home .icon-button');
  const last=async action=>assert.equal(await p.evaluate(()=>calls.at(-1)),action);
  const back=()=>overlay.getByRole('button',{name:'Назад',exact:true}).click();
  async function picture(name){
    // Let ongoing hover and press transitions finish before checking geometry.
    await p.evaluate(()=>Promise.allSettled(document.getAnimations().filter(a=>a instanceof CSSTransition).map(a=>a.finished)));
    if(!mac)assert.doesNotMatch(await p.locator('.settings-page,.screen.on:not([inert])').first().innerText(),/Mac|Safari|Finder|Яндекс|Защита от VPN/i);
    if(process.env.CHECK)await p.screenshot({path:path.join(process.env.CHECK,(wk?'wk-':'')+platform+'-'+name+'.png')});
    const layout=await overlay.evaluateAll(panels=>panels.flatMap(panel=>{
      const errors=[];
      if(panel.scrollWidth>panel.clientWidth+1)errors.push('horizontal overflow');
      for(const b of panel.querySelectorAll('button,summary')){
        if(b.closest('details:not([open])')&&!b.matches('summary'))continue;
        const r=b.getBoundingClientRect();if(!r.width||!r.height)continue;
        const x=r.x+r.width/2,y=r.y+r.height/2;
        if(r.left<0||r.right>innerWidth||b.scrollWidth>b.clientWidth+1||
          (!b.disabled&&y>32&&y<innerHeight&&!b.contains(document.elementFromPoint(x,y))))errors.push(b.outerHTML.slice(0,100));
      }
      return errors;
    }));
    assert.deepEqual(layout,[],platform+' '+name);
  }
  await p.goto(file);
  await el('body[data-platform='+platform+'] .today-row').first().waitFor();
  assert.equal(await el('#calendarOpen').isVisible(),mac);
  const close=el('.chrome button').first(),minimize=el('.chrome button').nth(1);
  if(!mac){
    assert.ok(await p.evaluate(()=>[document.documentElement,document.body,document.querySelector('.device')]
      .every(e=>getComputedStyle(e).borderRadius==='0px')),'Windows must have square corners');
    assert.ok((await close.boundingBox()).x>(await minimize.boundingBox()).x);
    assert.ok((await gear.boundingBox()).x<60);
    assert.equal(await el('.chrome button:visible').count(),2);
  }
  await picture('home');
  // A single desktop warning must not add an identical timer to every site.
  await p.evaluate(async()=>{
    fixture.rules.apps=['game','editor'];
    fixture.rules.domains=Array.from({length:200},(_,i)=>'site'+i+'.test');
    fixture.systemSites.countdowns=Object.fromEntries(fixture.rules.domains.map(d=>['domain:'+d,60]));
    Object.assign(fixture.systemSites.countdowns,{'app:game':60,'app:editor':900});
    await refresh();
  });
  assert.deepEqual(await el('.today-status:visible').allTextContents(),['До закрытия 01:00']);
  await p.evaluate(async()=>{
    fixture.rules.apps=[];fixture.rules.domains=['youtube.com'];
    delete fixture.systemSites.countdowns;
    await refresh();
  });
  await minimize.click();await close.click();
  assert.deepEqual(await p.evaluate(()=>calls),['minimize','close']);
  await gear.click();await menu.waitFor();
  await minimize.click();await last('minimize');
  assert.equal(await menu.locator('button.connection-row:visible').count(),mac?3:2);
  assert.equal(await row('guard').isVisible(),mac);
  assert.match(await row('service').innerText(),/Служба работает/);
  assert.ok(!await row('apps').isVisible());
  if(mac) {
    await p.evaluate(async()=>{
      Object.assign(fixture,{backgroundReady:false,proxyReady:false,backgroundStarting:true});
      await refresh();
    });
    assert.match(await row('service').innerText(),/Запуск службы/);
    assert.ok(!await row('apps').isVisible());
    assert.ok(!await menu.locator('.service-error').isVisible());
    assert.ok(await el('#lockAll').isDisabled());
    assert.ok(!await el('#togglePower').isDisabled(),'turning off a running rule stays available');
    await p.evaluate(async()=>{fixture.backgroundStarting=false;await refresh()});
    assert.ok(await row('apps').isVisible(),'real outages should still offer recovery');
    await p.evaluate(async()=>{fixture.backgroundReady=fixture.proxyReady=true;await refresh()});
    assert.match(await row('service').innerText(),/Служба работает/);
    assert.ok(!await row('apps').isVisible());
  }
  assert.doesNotMatch(await menu.innerText(),/Включить без закрепления|Выключить ограничения|До закрытия/);
  await picture('settings');
  const reminders=menu.locator('.service-details');
  await reminders.locator('summary').click();
  assert.match(await reminders.innerText(),/30, 15, 5 и 1 минуту.*Всю последнюю минуту.*таймер/);
  await picture('warnings');
  await reminders.locator('summary').click();
  await row('summary').hover();
  await p.waitForFunction(()=>+getComputedStyle(document.querySelector('[data-connection=summary]'),'::after').opacity>0);
  await p.mouse.down();
  await p.waitForFunction(()=>+getComputedStyle(document.querySelector('[data-connection=summary]'),'::after').opacity>.09);
  assert.equal(await menu.locator('.tap-wave').count(),0);
  await picture('pressed');
  await p.mouse.up();
  await row('system').waitFor();
  const filterSwitch=p.getByRole('switch',{name:'Сетевой фильтр'});
  assert.equal(await row('tabs').isVisible(),mac);
  assert.ok(!await row('connect').isVisible());
  assert.ok(await el('.site-edit.primary').isVisible());
  assert.ok(await filterSwitch.isChecked());
  assert.ok(!await el('.network-restore').isVisible());
  if(mac){
    await row('tabs').click();
    await el('.guard-page').waitFor();
    await back();
  }
  await picture('sites');
  await filterSwitch.click();await last('disconnectSites');
  await el('#toast').waitFor({state:'visible'});
  await p.evaluate(()=>dismissToast());
  assert.ok(!await filterSwitch.isChecked());
  assert.ok(!await row('connect').isVisible());
  assert.ok(!await el('.network-restore').isVisible());
  const setSites=sites=>p.evaluate(async sites=>{fixture.systemSites=sites;await refresh()},sites);
  await setSites({connected:false,conflict:true});
  assert.ok(!await row('connect').isVisible());
  assert.ok(!await filterSwitch.isVisible());
  assert.ok(await el('.site-edit.primary').isVisible());
  assert.match(await row('system').innerText(),/Другой прокси/);
  await picture('proxy-conflict');
  await setSites({connected:false});
  if(mac) {
    const tunnel={connected:false,tunnelOverride:true,browserStatus:{}};
    await setSites({...tunnel,network:{requested:false,running:false}});
    assert.ok(!await filterSwitch.isChecked());
    assert.match(await row('tabs').innerText(),/Ожидает/);
    assert.doesNotMatch(await overlay.innerText(),/VPN|защищ|проверяем/i);
    assert.ok(!await row('connect').isVisible());
    await picture('sites-idle');
    await setSites({...tunnel,network:{requested:true,running:false,starting:true}});
    assert.ok(!await row('connect').isVisible());
    assert.match(await row('system').innerText(),/Запуск/);
    await setSites({...tunnel,network:{requested:false,running:false,error:'Сетевая служба не ответила.'}});
    assert.match(await row('note').innerText(),/не ответила/);
    assert.match(await row('connect').innerText(),/Повторить/);
    await picture('sites-error');
    await setSites({...tunnel,canDisconnect:true,network:{requested:true,running:false}});
    assert.match(await row('system').innerText(),/Нет связи/);
    assert.doesNotMatch(await overlay.innerText(),/VPN/);
    assert.ok(await row('connect').isVisible());
    await picture('sites-retry');
    await setSites({...tunnel,network:{requested:true,running:true,enabled:true,proxyReady:true},canDisconnect:true});
    assert.ok(!await row('connect').isVisible());
    assert.match(await row('note').innerText(),/VPN/);
    assert.match(await row('tabs').innerText(),/Ожидает/);
    await p.evaluate(async()=>{fixture.systemSites.browserStatus={Safari:'ok',Chrome:'denied'};await refresh()});
    assert.match(await row('tabs').innerText(),/Нет доступа/);
    await picture('sites-vpn');
    assert.ok(await el('.network-restore').isVisible());
    await p.evaluate(async()=>{fixture.systemSites.browserStatus={Safari:'ok'};await refresh()});
    assert.match(await row('tabs').innerText(),/Есть доступ/);
    await p.evaluate(async()=>{fixture.rules.enabled=false;await refresh()});
    assert.doesNotMatch(await overlay.innerText(),/VPN|Есть доступ/);
    await p.evaluate(async()=>{fixture.rules.enabled=true;await refresh()});
    await setSites({connected:false,network:{requiresApproval:true}});
    await picture('sites-approval');
    await row('connect').click();await last('approveNetwork');
    await setSites({connected:false});
  }
  await picture('disconnected');
  await filterSwitch.click();await last('connectSites');
  await back();await row('counters').click();
  const ids=await el('[data-counter]').evaluateAll(list=>list.map(x=>x.dataset.counter));
  assert.deepEqual(ids.sort(),mac?['chrome','edge','safari','yandex']:['chrome','edge']);
  await picture('counters');
  if(mac) {
    await el('.counter-page .primary').click();await last('requestSafariAccess');
    await p.evaluate(async()=>{fixture.usage.tabAccess.safari='denied';await refresh()});
    await el('.counter-page .primary').click();await last('automationSettings');
  }
  await el(mac?'.counter-page>.header-link':'.counter-page .primary').click();
  await last('browserSetup');await picture('install');
  await el('.overlay .primary').click();await back();
  if(mac){
    await row('guard').click();await picture('vpn');
    await el('.overlay .switch').click();await last('vpnGuard');
    assert.equal(await p.evaluate(()=>fixture.rules.vpnGuard),false);
    await el('.guard-page>.secondary').click();await last('automationSettings');
    await back();
  }
  await p.evaluate(async()=>{fixture.backgroundReady=fixture.proxyReady=false;await refresh()});
  await row('apps').waitFor();await picture('offline');
  await row('apps').click();await last('restartService');
  await row('apps').waitFor({state:'hidden'});
  await p.keyboard.press('Escape');assert.ok(!await overlay.isVisible(),'Escape after service restart');
  await el('#togglePower').click();await last('toggle');
  assert.equal(await p.evaluate(()=>fixture.rules.enabled),false);
  await p.evaluate(async()=>{fixture.locked=fixture.rules.enabled=true;await refresh()});
  assert.ok(await el('#homeAdd').isEnabled());
  await gear.click();
  if(mac) {
    await row('guard').click();
    const guard=el('.guard-page .switch'),changes=()=>p.evaluate(()=>calls.filter(v=>v==='vpnGuard').length);
    const before=await changes();
    assert.ok(await guard.isEnabled());
    await guard.click();
    assert.match(await overlay.innerText(),/скроет браузер/);
    assert.match(await overlay.innerText(),/снятия замка/);
    await picture('confirm-guard');
    await el('.guard-confirm .secondary').click();
    assert.equal(await changes(),before);
    assert.ok(await guard.isEnabled());
    await guard.click();await el('.guard-confirm .primary').click();
    assert.equal(await changes(),before+1);
    assert.ok(await guard.isChecked());
    assert.ok(await guard.isDisabled());
    assert.ok(await el('.guard-confirm').isHidden());
    await back();
  }
  await row('summary').click();
  assert.ok(await filterSwitch.isChecked());
  assert.ok(await filterSwitch.isDisabled());
  assert.ok(!await el('.network-restore').isVisible());
  await picture('sites-locked');
  await setSites({connected:false,conflict:true,canDisconnect:true});
  assert.ok(await el('.network-restore').isDisabled());
  assert.ok(!await el('.network-restore').isVisible());
  assert.ok(await el('.sites-page .locked-note').isVisible());
  await picture('sites-locked-conflict');
  await p.keyboard.press('Escape');assert.ok(!await overlay.isVisible());
  if(mac){
    await p.evaluate(async()=>{
      fixture.locked=fixture.rules.enabled=false;
      delete fixture.rules.vpnGuard;
      fixture.systemSites={connected:true,canDisconnect:true};
      calls.length=0;await refresh();
    });
    await el('#lockAll').click();
    assert.match(await el('.confirm-copy').innerText(),/24 часа/);
    await el('.confirm-sheet .primary').click();
    assert.match(await el('.confirm-copy').innerText(),/скроет браузер/);
    await p.keyboard.press('Escape');
    assert.deepEqual(await p.evaluate(()=>calls),[]);
    await el('#lockAll').click();
    await el('.confirm-sheet .primary').click();
    await el('.confirm-sheet .primary').click();
    assert.deepEqual(await p.evaluate(()=>calls),['vpnGuard','lock']);
    assert.equal(await p.evaluate(()=>fixture.rules.vpnGuard),true);
  }
  assert.deepEqual(faults,[]);
  console.log('PASS',wk?'WebKit':'Chrome',platform,'settings, counters, network controls, service, lock, window buttons');
  await p.close();
}
(async()=>{
  const browser=wk?await webkit.launch():await chromium.launch({channel:'chrome'});
  try { for(const platform of ['windows','mac'])await check(browser,platform); }
  finally {await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1});
