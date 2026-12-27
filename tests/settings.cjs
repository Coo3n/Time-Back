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
      else if(mac&&action==='vpnGuard'&&!s.locked)s.rules.vpnGuard=payload.enabled;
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
  await row('summary').hover();
  await p.waitForFunction(()=>+getComputedStyle(document.querySelector('[data-connection=summary]'),'::after').opacity>0);
  await p.mouse.down();
  await p.waitForFunction(()=>+getComputedStyle(document.querySelector('[data-connection=summary]'),'::after').opacity>.09);
  assert.equal(await menu.locator('.tap-wave').count(),0);
  await picture('pressed');
  await p.mouse.up();
  await el('.site-advanced summary').click();await picture('sites');
  await el('.network-restore').click();await last('disconnectSites');
  await row('connect').waitFor();
  if(mac) {
    await p.evaluate(async()=>{fixture.systemSites.network={requiresApproval:true};await refresh()});
    await row('connect').click();await last('approveNetwork');
    await p.evaluate(async()=>{delete fixture.systemSites.network;await refresh()});
  }
  await picture('disconnected');
  await row('connect').click();await last('connectSites');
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
    await el('.overlay .secondary').click();await last('automationSettings');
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
  assert.equal(await el('#homeAdd').isDisabled(),!mac);
  await gear.click();
  if(mac) {
    await row('guard').click();assert.ok(await el('.overlay .switch').isDisabled());await back();
  }
  await row('summary').click();await el('.site-advanced summary').click();
  assert.ok(await el('.network-restore').isDisabled());
  await p.keyboard.press('Escape');assert.ok(!await overlay.isVisible());
  assert.deepEqual(faults,[]);
  console.log('PASS',wk?'WebKit':'Chrome',platform,'settings, counters, network controls, service, lock, window buttons');
  await p.close();
}
(async()=>{
  const browser=wk?await webkit.launch():await chromium.launch({channel:'chrome'});
  try { for(const platform of ['windows','mac'])await check(browser,platform); }
  finally {await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1});
