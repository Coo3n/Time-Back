// Fixed local dates, simulated native calls only. No user activity is read or written.
const {chromium,webkit}=require('playwright');
const assert=require('node:assert/strict');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
(async()=>{
  const wk=!!process.env.WEBKIT;
  const browser=wk?await webkit.launch():await chromium.launch({channel:'chrome'});
  try{
    const page=await browser.newPage({viewport:{width:390,height:566},reducedMotion:'no-preference'});
    page.setDefaultTimeout(2500);
    const errors=[];
    page.on('pageerror',err=>errors.push(err.message));
    await page.clock.setFixedTime(new Date(2026,11,26,12));
    await page.addInitScript(()=>{
      window.mockDays={};
      window.reads=0;
      window.pywebview={api:{call:async action=>{
        if(action==='attemptStats'){
          window.reads++;
          if(window.failRead)throw Error('offline');
          return {days:structuredClone(window.mockDays)};
        }
        if(action==='state')return {rules:{start:'12:00',end:'13:00',apps:[],domains:[],days:[0]},usage:{},names:{},platform:'mac'};
        return {};
      }}};
    });
    await page.goto(pathToFileURL(process.env.TEST_HTML||path.resolve(__dirname,'../desktop/index.html')).href);
    const view=page.locator('.calendar-page');
    const chosen=page.locator('.cal-day[aria-pressed=true]');
    const day=k=>page.locator('.cal-day[data-date="'+k+'"]');
    const press=async target=>{
      const handle=await target.elementHandle();
      const geometry=await target.boundingBox();
      await page.mouse.down();
      await page.waitForFunction(e=>{
        const s=getComputedStyle(e,'::after');
        return s.content!=='none'&&Number(s.opacity)>0&&s.pointerEvents==='none';
      },handle);
      assert.equal(await target.locator('.tap-wave').count(),0);
      assert.deepEqual(await target.boundingBox(),geometry,'press must not shift the control');
      await page.mouse.up();
      await handle.dispose();
    };
    const snap=async label=>{
      await page.mouse.move(7,7);
      await page.waitForTimeout(210);
      if(process.env.CHECK)await page.screenshot({path:path.join(process.env.CHECK,(wk?'':'chrome-')+label+'.png')});
      assert.ok(await view.evaluate(p=>p.scrollWidth<=p.clientWidth&&p.scrollHeight<=p.clientHeight),label+' overflow');
      assert.ok(await view.locator('.cal-day:enabled').evaluateAll(days=>days.every(e=>{
        const r=e.getBoundingClientRect();
        return e.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2));
      })),label+' inaccessible day');
    };
    const trigger=page.locator('#calendarOpen');
    await page.waitForSelector('#calendarOpen:enabled');
    const triggerBg=e=>getComputedStyle(e).backgroundColor;
    const bg=await trigger.evaluate(triggerBg);
    await trigger.hover();await page.waitForTimeout(170);
    assert.notEqual(await trigger.evaluate(triggerBg),bg);
    await press(trigger);
    await view.waitFor();
    assert.equal(await chosen.innerText(),'26');
    assert.equal(await view.locator('.cal-day').count(),31);
    assert.equal(await view.locator('.cal-day:disabled').count(),5);
    assert.equal(await view.locator('.cal-day[data-level=unknown]').count(),26);
    assert.equal(await view.locator('.cal-day').first().evaluate(e=>e.style.gridColumnStart),'2');
    assert.ok(await page.locator('.cal-next').isDisabled());
    await snap('empty');
    await page.evaluate(async()=>{
      // Previous week 28 attempts / 14 h. Last week 7 attempts / 14 h.
      [2,0,9,0,0,0,1,7,0,2,1,5,0,7,3,2,10,1,2,1,0,0,3,0,1,5].forEach((sites,i)=>{
        if(i!==3)mockDays['2026-12-'+String(i+1).padStart(2,'0')]={sites,minutes:i===4?0:120};
      });
      mockDays['2026-12-26']={sites:3,apps:2,off:1,pauses:1,minutes:164};
      await refreshCalendar();
    });
    assert.deepEqual(await page.locator('.cal-comparison b').allTextContents(),['2','0,5']);
    assert.deepEqual(await page.locator('.cal-values b').allTextContents(),['3','2','1','1']);
    await snap('filled');
    const date=day('2026-12-15');
    const style=e=>getComputedStyle(e).boxShadow;
    const before=await date.evaluate(style);
    await date.hover();await page.waitForTimeout(180);
    assert.notEqual(await date.evaluate(style),before);
    await press(date);
    assert.equal(await chosen.innerText(),'15');
    await page.mouse.move(7,7);
    await page.waitForFunction(()=>Number(getComputedStyle(document.querySelector('.cal-day[aria-pressed=true]'),'::after').opacity)===0);
    await page.evaluate(async()=>{mockDays['2026-12-17'].minutes=0;await refreshCalendar()});
    assert.equal(await chosen.innerText(),'15');
    assert.equal(await page.locator('.cal-comparison').count(),0);
    await day('2026-12-05').click();
    assert.equal(await chosen.getAttribute('data-level'),'off');
    await day('2026-12-04').click();
    assert.equal(await chosen.getAttribute('data-level'),'unknown');
    assert.equal(await page.locator('.cal-values').count(),0);
    await page.locator('.cal-previous').click();
    assert.equal(await view.locator('.cal-day').first().evaluate(e=>e.style.gridColumnStart),'7');
    await page.evaluate(async()=>{
      for(let d=11;d<=30;d++)mockDays['2026-11-'+d]={minutes:90,apps:2};
      mockDays['2026-12-17'].minutes=120;
      await refreshCalendar();
    });
    await day('2026-11-30').click();
    await snap('six-weeks');
    await chosen.focus();
    await page.keyboard.press('ArrowRight');
    assert.equal(await chosen.getAttribute('data-date'),'2026-12-01');
    assert.ok(await chosen.evaluate(e=>document.activeElement===e&&e.matches(':focus-visible')));
    const tab=wk&&process.platform==='darwin'?'Alt+Tab':'Tab';
    await page.keyboard.press(tab);
    assert.ok(await view.locator('.header-link').evaluate(e=>document.activeElement===e),'Tab stays in the calendar');
    await page.keyboard.press('Shift+'+tab);
    assert.ok(await chosen.evaluate(e=>document.activeElement===e),'Shift+Tab returns to the selected date');
    await page.keyboard.press('ArrowLeft');
    assert.equal(await chosen.getAttribute('data-date'),'2026-11-30');
    await page.locator('.cal-next').focus();
    await page.keyboard.press('Enter');
    assert.equal(await chosen.getAttribute('data-date'),'2026-12-26');
    assert.ok(await chosen.evaluate(e=>document.activeElement===e),'Focus moves off the disabled next-month button');
    await page.evaluate(async()=>{window.failRead=true;await refreshCalendar()});
    assert.match(await page.locator('.cal-detail').innerText(),/Не удалось/);
    await page.keyboard.press('Escape');
    assert.equal(await view.count(),0);
    const calls=await page.evaluate(()=>reads);
    await page.evaluate(()=>refreshCalendar());
    assert.equal(await page.evaluate(()=>reads),calls);
    assert.deepEqual(errors,[]);
    console.log('PASS:',wk?'WebKit':'Chrome','month grid, unknown/off, no false trend, rates, hover, press, selection, refresh, arrows, focus, errors');
  }finally{await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1});
