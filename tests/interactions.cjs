// Local WebView UI with a simulated native bridge. Uses no browser profile or real rules.
const {chromium,webkit} = require('playwright');
const {pathToFileURL} = require('node:url');
const path = require('node:path');
const assert = require('node:assert/strict');

(async () => {
  const wk = !!process.env.WEBKIT;
  const browser = wk ? await webkit.launch() : await chromium.launch({channel:'chrome',ignoreDefaultArgs:['--hide-scrollbars']});
  try {
    const p = await browser.newPage({viewport:{width:390,height:566},reducedMotion:'no-preference'});
    p.setDefaultTimeout(3000);
    const errors=[];
    p.on('pageerror',err=>errors.push(err.message));
    await p.addInitScript(()=>{
      const base = {start:'18:15',end:'03:30',days:[0,1,2,3,4],scheduleEnabled:true,scheduleMode:'allow',limitMinutes:30};
      const s = window.testState = {platform:'mac',backgroundReady:true,proxyReady:true,systemSites:{connected:true,canDisconnect:true},
        rules:{...base,enabled:true,vpnGuard:true,apps:[],domains:['youtube.com','discord.com','twitch.tv'],schedules:{'domain:youtube.com':base}},
        locked:false,emergencyAvailable:true,names:{},usage:{seconds:{'domain:youtube.com':362},tabAccess:{chrome:'ok'},browsers:['chrome']}};
      window.pywebview={api:{call:async action=>{
        if(action==='state'){
          s.usage.updated=Date.now()/1000;
          s.usage.date=localDay();
          return structuredClone(s);
        }
        if(action==='catalog')return {items:['ivi.ru','okko.tv','kion.ru'].map(id=>({id,name:id}))};
        return {};
      }}};
    });
    await p.goto(pathToFileURL(process.env.TEST_HTML||path.resolve(__dirname,'../desktop/index.html')).href);
    await p.locator('.today-row').first().waitFor();
    // Observe the end states of hover without arbitrary transition sleeps.
    const immediate=await p.addStyleTag({content:'*,*::after,*::before {transition:none!important}'});
    const shot=async label=>{
      if(process.env.CHECK)await p.screenshot({path:path.join(process.env.CHECK,(wk?'wk-':'')+label+'.png')});
    };
    const inspected=new Set();
    async function inspect(...selectors) {
      for(const selector of selectors){
        const el=p.locator(selector).first();
        await p.mouse.move(195,10);
        const style=e=>{
          const s=getComputedStyle(e),highlight=getComputedStyle(e.closest('.target-row')||e,'::after');
          return [s.color,s.backgroundColor,s.borderColor,s.boxShadow,s.backgroundImage,+highlight.opacity];
        };
        const normal=await el.evaluate(style);
        await el.hover();
        const hovered=await el.evaluate(style);
        const disabled=await el.isDisabled();
        if(disabled)assert.deepEqual(hovered,normal,'disabled hover '+selector);
        else assert.notDeepEqual(hovered,normal,'hover '+selector);
        if(selector==='#budgetSwitch'&&!disabled){
          assert.equal(await p.locator('#hoursPanel+.divider').evaluate(e=>getComputedStyle(e).backgroundColor),'rgba(0, 0, 0, 0)');
        }
        if(selector==='.budget button.selected') {
          assert.equal(hovered[0],'rgb(21, 35, 65)');
          assert.equal(hovered[1],'rgb(248, 250, 255)');
          await shot('budget-hover');
        }
        if(!await el.evaluate(e=>e.matches('input,select,.chrome button'))) {
          const geometry=e=>[e,...e.querySelectorAll('svg,span')].map(node=>{
            const {left,top,width,height}=node.getBoundingClientRect();
            return [left,top,width,height];
          });
          const before=await el.evaluate(geometry);
          await p.mouse.down();
          const pressed=await el.evaluate(e=>{
            const surface=e.closest('.target-row')||e;
            const overlay=getComputedStyle(surface,'::after');
            const style=getComputedStyle(surface);
            return {
              clipped:overlay.inset==='0px'&&overlay.borderRadius===style.borderRadius&&
                overlay.position==='absolute'&&overlay.pointerEvents==='none'&&style.position!=='static',
              wash:overlay.content!=='none'&&+overlay.opacity>0&&+overlay.opacity<.17,
              still:style.opacity==='1'&&!e.querySelector('.tap-wave')
            };
          });
          assert.deepEqual(await el.evaluate(geometry),before,'no shift '+selector);
          if(disabled)assert.equal(pressed.wash,false,'disabled press '+selector);
          else assert.deepEqual(pressed,{clipped:true,wash:true,still:true},'press '+selector+': '+JSON.stringify(pressed));
          if(!disabled&&await el.evaluate(e=>e.matches('.today-row,.target-row button,.connection-row,.preset-row:not(.preset-panel>.category-choice),.choice'))){
            assert.ok(hovered.at(-1)>0&&(await el.evaluate(style)).at(-1)>hovered.at(-1),'press strengthens hover '+selector);
            assert.ok(await el.evaluate(e=>{
              const row=e.closest('.target-row')||e;
              if(row!==e&&getComputedStyle(e,'::after').content!=='none')return false;
              const line=entry=>entry.matches('.today-row')
                ?getComputedStyle(entry.querySelector('.today-copy')).borderTopColor
                :getComputedStyle(entry,'::before').backgroundColor;
              return getComputedStyle(row,'::after').backgroundImage.startsWith('linear-gradient')&&
                [row,row.nextElementSibling].every(entry=>!entry||!entry.previousElementSibling||line(entry)==='rgba(0, 0, 0, 0)');
            }),selector+' uses one continuous highlight with clear edges');
          }
          if(['.add-type-choice','.filters button.selected','.category-choice','.days button.unselected','.choice','#togglePower','#budgetSwitch','#calendarOpen','#addSlot','.slot-remove'].includes(selector)){
            await shot('press'+selector.replace(/[^a-zA-Z]+/g,'-'));
          }
          await p.mouse.move(160,8);
          await p.mouse.up();
        }
        inspected.add(selector);
      }
    }
    async function toastCheck(text,tone,label){
      await p.evaluate(([t,k])=>toast(t,k),[text,tone]);
      await p.waitForFunction(()=>getComputedStyle(document.getElementById('toast')).opacity==='1');
      const overlaps=await p.evaluate(()=>{
        const toast=document.getElementById('toast'),box=toast.getBoundingClientRect();
        const panel=document.querySelector('.overlay')||document.querySelector('.screen.on');
        const bad=[];
        if(box.left<0||box.right>innerWidth||box.top<32||box.bottom>innerHeight||toast.scrollWidth>toast.clientWidth)bad.push('clipped');
        for(const e of panel.querySelectorAll('button,summary,input,select')){
          const r=e.getBoundingClientRect();
          const x=r.left+r.width/2,y=r.top+r.height/2;
          if(y>box.top&&y<box.bottom&&e.contains(document.elementFromPoint(x,y)))bad.push(e.id||e.className);
        }
        return bad;
      });
      assert.deepEqual(overlaps,[],label);
      assert.equal(await p.locator('#toast').innerText(),text);
      await shot(label);
      await p.evaluate(()=>dismissToast());
    }
    await inspect('.chrome button:first-child','#calendarOpen','#commonRules','#togglePower','#lockAll','#home .icon-button','#home .nav-row','.today-row','#homeAdd');
    await toastCheck('Новые правила закреплены','success','success');
    await p.locator('#homeAdd').click();
    assert.deepEqual(await p.getByRole('menuitem').allInnerTexts(),['Приложение','Сайт']);
    await inspect('.add-type-choice');
    await p.getByRole('menuitem',{name:'Сайт',exact:true}).click();
    await inspect('.site-picker input','.site-picker .primary:disabled','.site-picker .head .header-link','.category-choice','.site-picker [data-kind=cinema]');
    await toastCheck('Проверь адрес сайта.','error','sheet');
    await p.locator('.site-picker input').fill('example.com');
    await inspect('.site-picker .primary:enabled');
    await p.keyboard.press('Escape');
    await p.locator('#home .nav-row').click();
    await inspect('#searchInput','.filters button.selected','.filters button:not(.selected)','.target-row .item','.row-remove','.preset-trigger','#addButton','#list .header-link');
    await toastCheck('Убрано из списка: '+('verylongdomain.'.repeat(8))+'test','success','long');
    await p.locator('.row-remove').first().click();
    await inspect('.target-menu-remove');
    await p.locator('.target-menu-remove').click();
    await inspect('.remove-sheet .danger');
    await toastCheck('Не удалось убрать сайт. Попробуй ещё раз.','error','remove-warning');
    await p.locator('.remove-sheet .secondary').click();
    await p.locator('.preset-trigger').click();
    await inspect('.preset-row','#presets .back');
    await p.locator('.preset-row').nth(2).click();
    await inspect('.preset-panel .category-choice','.choice','.overlay .primary');
    await toastCheck('Не удалось сохранить правила. Попробуй ещё раз.','error','error');
    await p.keyboard.press('Escape');
    await p.evaluate(()=>edit('domain:youtube.com','home'));
    await inspect('#editor .back','#editor input[type=time]','.days button.unselected','.days button:not(.unselected)','#budgetSwitch','.budget button:not(.selected)','.budget button.selected','#audioPanel [title]','#editor .foot button');
    await inspect('#addSlot');
    await p.locator('#addSlot').click();
    await inspect('.slot-remove','#jumpToBudget');
    await p.locator('.slot-remove').last().click();
    await p.locator('#audioPanel [title]').click();
    await p.locator('#audioPanel [title]').waitFor();
    await toastCheck('Со звуком время идёт и в фоне. Пауза или выключенный звук останавливают фоновый отсчёт.','info','audio');
    await p.evaluate(()=>{show('home');showSettings()});
    await toastCheck('Связь восстановлена','success','settings-toast');
    await inspect('.connection-row:enabled','.settings-page .header-link','.service-details summary');
    await p.evaluate(()=>showBrowserSettings());
    await inspect('.sites-page .switch','.sites-page .wide:visible','[data-connection=tabs]');
    await p.evaluate(async()=>{testState.systemSites.connected=false;testState.systemSites.conflict=true;await refresh()});
    await inspect('.network-restore');
    await p.evaluate(async()=>{testState.systemSites.connected=true;testState.systemSites.conflict=false;await refresh()});
    await p.evaluate(()=>guardSettings());
    await inspect('.settings-page .switch','.guard-page>.secondary');
    await p.evaluate(async()=>{testState.locked=true;await refresh()});
    await inspect('.settings-page .switch:disabled');
    await p.evaluate(async()=>{testState.locked=false;await refresh()});
    await p.evaluate(()=>showCounters(showSettings));
    await toastCheck('Пока нет связи. Проверь, включено ли расширение.','info','counters');
    await p.evaluate(async()=>{document.querySelector('.overlay').remove();testState.locked=true;await refresh()});
    await inspect('#emergency');
    await p.evaluate(()=>beginAddition({keys:['domain:example.org','domain:example.net']},'home'));
    await inspect('#draftPicker');
    await p.evaluate(()=>{returnFromEditor();edit('domain:youtube.com')});
    await inspect('.days button:enabled','#budgetSwitch:enabled','.budget button.selected:enabled');
    await p.evaluate(()=>show('home'));
    await immediate.evaluate(e=>e.remove());
    const row=p.locator('.today-row').first();
    await row.hover({position:{x:50,y:18}});
    await p.mouse.down();
    await p.waitForFunction(()=>+getComputedStyle(document.querySelector('.today-row'),'::after').opacity>.09);
    await shot('pressed-row');
    assert.equal(await row.locator('.tap-wave').count(),0);
    await p.mouse.move(120,12);
    await p.mouse.up();
    await p.waitForFunction(()=>+getComputedStyle(document.querySelector('.today-row'),'::after').opacity===0);
    await p.emulateMedia({reducedMotion:'reduce'});
    await row.hover();
    await p.mouse.down();
    assert.equal(await p.locator('.tap-wave').count(),0);
    assert.deepEqual(await row.evaluate(e=>{const s=getComputedStyle(e,'::after');return [s.transitionDuration,+s.opacity>0]}),['0s',true]);
    await p.mouse.move(120,12);
    await p.mouse.up();
    await row.focus();
    await p.keyboard.press(wk&&process.platform==='darwin'?'Alt+Tab':'Tab');
    assert.ok(await p.evaluate(()=>document.activeElement.matches('button:focus-visible')&&document.activeElement!==document.querySelector('.today-row')));
    // Exercise real pointer and keyboard states with the shipping transitions.
    for(const platform of ['mac','windows']){
      const reduce=platform==='windows';
      await p.emulateMedia({reducedMotion:reduce?'reduce':'no-preference'});
      await p.evaluate(async platform=>{
        testState.platform=platform;testState.locked=false;await refresh();showSettings();
      },platform);
      const item=p.locator('.settings-home [data-connection=summary]');
      const feedback=e=>{
        const wash=getComputedStyle(e,'::after');
        const arrow=e.querySelector('svg:last-child').getBoundingClientRect();
        return {opacity:Number(wash.opacity),duration:wash.transitionDuration,
          clipped:wash.borderRadius===getComputedStyle(e).borderRadius&&wash.inset==='0px',
          geometry:[arrow.width,arrow.height,arrow.x,arrow.y,e.offsetWidth,e.offsetHeight,e.childElementCount],
          still:getComputedStyle(e).opacity==='1'&&!e.querySelector('.tap-wave')};
      };
      await item.hover();
      await p.waitForTimeout(170);
      const before=await item.evaluate(feedback);
      assert.ok(before.opacity>0&&before.opacity<.1);
      await p.mouse.down();
      await p.waitForTimeout(80);
      const down=await item.evaluate(feedback);
      assert.deepEqual(down.geometry,before.geometry,'row and arrow must not jump');
      assert.ok(down.still&&down.clipped&&down.opacity>before.opacity&&down.opacity<.2,JSON.stringify(down));
      if(reduce)assert.equal(down.duration,'0s');
      await shot('settings-pressed-'+platform);
      await p.mouse.move(186,11);
      await p.mouse.up();
      await p.waitForFunction(()=>+getComputedStyle(document.querySelector('[data-connection=summary]'),'::after').opacity===0);
      assert.equal((await item.evaluate(feedback)).opacity,0,'released outside');
      await item.focus();
      await p.keyboard.down('Space');
      await p.waitForTimeout(80);
      const keyDown=await item.evaluate(feedback);
      assert.equal(keyDown.opacity,down.opacity,'keyboard wash on '+platform);
      assert.ok(keyDown.still&&await item.evaluate(e=>e.matches(':focus-visible')));
      await p.keyboard.up('Space');
      await p.locator('.preferences.sites-page').waitFor();
      assert.equal(await p.locator('.preferences .tap-wave').count(),0);
      await p.keyboard.press('Escape');
    }
    // Keep the thumb's whole hit area outside the row, not just its painted pixels.
    const checkRail=async(selector,item,scrollable=true)=>{
      const scroller=p.locator(selector);
      const metrics=await scroller.evaluate((list,child)=>{
        const row=list.querySelector(child).getBoundingClientRect();
        return {rail:list.offsetWidth-list.clientWidth,
          gap:list.getBoundingClientRect().left+list.clientWidth-row.right,
          scrollable:list.scrollHeight>list.clientHeight,right:row.right};
      },item);
      assert.ok(metrics.rail>=10&&metrics.gap>=3,selector+' '+JSON.stringify(metrics));
      assert.equal(metrics.scrollable,scrollable,selector);
      return metrics.right;
    };
    await p.evaluate(async platform=>{
      testState.platform=platform;
      testState.rules.domains.push(...Array.from({length:30},(_,i)=>'long-domain-name-'+i+'.example.org'));
      await refresh();show('home');
    },wk?'mac':'windows');
    await checkRail('#todayList','.today-row');
    const list=p.locator('#todayList'),box=await list.boundingBox();
    const x=box.x+box.width-5,y=box.y+13;
    await p.mouse.move(x,y);await p.mouse.down();
    await p.mouse.move(x,y+72,{steps:10});await p.mouse.up();
    await p.waitForFunction(()=>document.getElementById('todayList').scrollTop>0);
    await shot('scroll-home');
    await p.locator('#home .nav-row').click();
    const right=await checkRail('#list>.items','.target-row');
    await shot('scroll-all');
    await p.locator('#searchInput').fill('discord');
    assert.equal(await checkRail('#list>.items','.target-row',false),right,'filtering keeps the menu in place');
    await p.evaluate(()=>{show('home');edit('common','home');addSlot();addSlot()});
    await checkRail('.settings-scroll','.slot');
    await p.evaluate(async()=>{
      testState.platform='windows';await refresh();show('home');
      document.getElementById('home').dataset.sky='day';
      addSite();
    });
    const titleBarColor=()=>p.locator('#windowBar').evaluate(e=>getComputedStyle(e).color);
    assert.equal(await titleBarColor(),'rgb(248, 250, 255)','light Windows controls on the site picker');
    await p.locator('.site-picker [data-kind=cinema]').click();
    assert.equal(await titleBarColor(),'rgb(248, 250, 255)','light Windows controls on the preset panel');
    assert.deepEqual(errors,[]);
    console.log('PASS:',wk?'WebKit':'Chrome',inspected.size,'states, row dividers, draggable scrollbars, Mac/Windows feedback, disabled controls, keyboard, reduced motion and 8 toast layouts');
  } finally {await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1});
