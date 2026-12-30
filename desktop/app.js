'use strict';
// Match the Windows title bar before pywebview finishes its first state request.
if(typeof navigator!=='undefined'&&navigator.platform?.startsWith('Win')&&document.body?.dataset)document.body.dataset.platform='windows';
let state=null, currentFilter='all',current=null,budget=30, iconCache=new Map(), loading=null;
let requestId=0;const replies=new Map();
window.nativeResponse=(id,response)=>{const p=replies.get(id);if(!p)return;replies.delete(id);clearTimeout(p.timer);response?.error?p.reject(new Error(response.error)):p.resolve(response)};
function nativeTimeout(action){return action==='pickApps'?null:['connectSites','disconnectSites'].includes(action)?180000:15000}
function nativeCall(action,payload={}){
 if(window.pywebview?.api)return window.pywebview.api.call(action,payload).then(r=>{if(r?.error)throw Error(r.error);return r});
 if(window.webkit?.messageHandlers?.timeback)return new Promise((resolve,reject)=>{let id=++requestId;const timeout=nativeTimeout(action);const timer=timeout===null?null:setTimeout(()=>{if(replies.has(id)){replies.delete(id);reject(Error('Приложение не отвечает'))}},timeout);replies.set(id,{resolve,reject,timer});window.webkit.messageHandlers.timeback.postMessage({id,action,payload})});
 return Promise.reject(Error('Открой интерфейс через приложение Time Back'));
}
let toastTimer;
function positionToast(){
 const node=document.getElementById('toast'),panel=document.querySelector('.overlay')||document.querySelector('.screen.on');
 if(!panel||!node.offsetHeight)return;
 const bounds=node.parentElement.getBoundingClientRect(),height=node.offsetHeight;
 const bottom=16,gap=8;
 // The sheet stays centred if there's already room for the notification.
 if(panel.matches('.input-sheet,.preferences')){
  const needed=height+bottom+12;
  const available=bounds.height-(panel.classList.contains('preferences')?32:0);
  const deficit=panel.scrollHeight+2*needed-available;
  panel.style.setProperty('--toast-space',Math.max(0,Math.min(needed,deficit))+'px');
  node.style.bottom=Math.max(bottom,bounds.bottom-panel.getBoundingClientRect().bottom-12-height)+'px';
  return;
 }
 const footer=panel.querySelector(':scope > :is(.buttons,.bottom-actions,.home-actions,.foot)');
 const scroll=panel.querySelector(':scope > :is(.items,.settings-scroll,#todayList)');
 const atEnd=scroll&&scroll.scrollTop>0&&scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight<2;
 const anchor=scroll?.querySelector(':focus-visible')||scroll?.querySelector('button:hover');
 const inset=footer?.offsetHeight?gap:bottom;
 panel.style.setProperty('--toast-space',height+gap+inset+'px');
 const offset=footer?.offsetHeight?bounds.bottom-footer.getBoundingClientRect().top:0;
 node.style.bottom=offset+inset+'px';
 // Retain the visible end of a scrolled editor and the keyboard focus.
 if(atEnd)scroll.scrollTop=scroll.scrollHeight;
 else if(anchor&&anchor.getBoundingClientRect().bottom>scroll.getBoundingClientRect().bottom)
  anchor.scrollIntoView({block:'nearest'});
}
function toast(text,tone='info'){
 dismissToast();
 const node=document.getElementById('toast'),icon=drawIcon('check'),copy=document.createElement('span');
 if(tone!=='success')icon.querySelector('path').setAttribute('d',tone==='error'?'M12 5v9M12 18v.5':'M12 10v8M12 5v.5');
 copy.textContent=text;
 node.setAttribute('aria-live',tone==='error'?'assertive':'polite');
 node.setAttribute('aria-atomic','true');
 node.dataset.tone=tone;node.replaceChildren(icon,copy);node.style.display='flex';
 positionToast();
 const panel=document.querySelector('.overlay')||document.querySelector('.screen.on');
 const footer=panel?.querySelector(':scope > :is(.buttons,.bottom-actions,.home-actions,.foot)');
 // Home notices and connection state can change while a toast is visible.
 node.resize=new ResizeObserver(()=>panel?.isConnected?positionToast():dismissToast());
 node.resize.observe(footer||panel);
 const resume=()=>{toastTimer=setTimeout(dismissToast,Math.max(3300,Math.min(9000,String(text).length*65)))};
 if(copy.scrollHeight>copy.clientHeight){
  copy.tabIndex=0;
  copy.onmouseenter=copy.onfocus=()=>clearTimeout(toastTimer);
  copy.onmouseleave=copy.onblur=()=>{clearTimeout(toastTimer);if(!copy.matches(':focus,:hover'))resume()};
 }
 resume();
}
function dismissToast(){
 clearTimeout(toastTimer);
 const node=document.getElementById('toast');
 if(!node?.style.display||node.style.display==='none')return;
 node.resize?.disconnect();node.resize=null;
 node.style.display='none';
 document.querySelectorAll('.overlay,.screen').forEach(panel=>panel.style.removeProperty('--toast-space'));
}
function show(id){dismissToast();closeAddMenu(false);document.querySelectorAll('.screen').forEach(e=>e.classList.toggle('on',e.id===id));if(id==='list')renderList();if(id==='presets')renderPresets()}
function effective(key){const r=state.rules,s=r.schedules?.[key]||r;return{start:s.start??r.start,end:s.end??r.end,days:s.days??r.days,scheduleMode:s.scheduleMode||'allow',extraSlots:s.extraSlots||[],scheduleEnabled:s.scheduleEnabled!==false,limitMinutes:s.limitMinutes||0,backgroundAudio:s.backgroundAudio??(key==='domain:youtube.com'||key?.endsWith('.youtube.com'))}}
const knownSites={'youtube.com':['YouTube','youtube'],'discord.com':['Discord','discord'],'twitch.tv':['Twitch','twitch']};
// A content rule shares one budget across sites. A preset adds whole domains.
const categories={
 'category:series':{id:'series',action:'addSeries',name:'Сериалы',description:'Сериалы, аниме и дорамы',scope:'Часы и лимит общие для всех сериалов.',check:'Проверка сериалов'},
 'category:movies':{id:'movies',action:'addMovies',name:'Фильмы',description:'Страницы просмотра фильмов',scope:'Часы и лимит общие для всех фильмов.',check:'Проверка фильмов'},
 'category:shorts':{id:'shorts',action:'addShorts',name:'Короткие видео',description:'Shorts, Reels, VK Клипы и TikTok',scope:'Один лимит на Shorts, Reels, VK Клипы и TikTok.',check:'Короткие видео'}
};
function categoryKeys(){return Object.keys(categories).filter(key=>state.rules[categories[key].id])}
function categoryBrowsers(key){return state.usage?.[categories[key].id+'Browsers']||[]}
function names(key){if(categories[key])return categories[key].name;if(key==='common')return'Общие правила';let value=key.slice(key.indexOf(':')+1);return key.startsWith('app:')?(state.names[value]||value.split(/[\\/]/).pop().replace(/\.exe$/i,'')):(value==='*'?'Все сайты':knownSites[value]?.[0]||value)}
function localDay(){const d=new Date();return d.getFullYear()+'-'+String(d.getMonth()+1).padStart(2,'0')+'-'+String(d.getDate()).padStart(2,'0')}
function total(key){return state.usage?.date===localDay()?(state.usage.seconds?.[key]||0):0}
function scheduleAllows(s,now=new Date()){
 if(s.scheduleEnabled===false)return true;
 const day=(now.getDay()+6)%7,t=String(now.getHours()).padStart(2,'0')+':'+String(now.getMinutes()).padStart(2,'0');
 const inside=[s,...(s.extraSlots||[])].some(({start,end,days})=>start<end
   ? days.includes(day)&&start<=t&&t<end
   : days.includes(day)&&t>=start||days.includes((day+6)%7)&&t<end);
 return s.scheduleMode==='block'?!inside:inside;
}
const dayMinutes=1440,weekMinutes=7*dayMinutes;
function minuteOfDay(time){const [h,m]=time.split(':').map(Number);return h*60+m}
function clockTime(minute){
 const t=minute%dayMinutes;
 return String(Math.floor(t/60)).padStart(2,'0')+':'+String(t%60).padStart(2,'0');
}
// Civil minutes, Monday first. Keep Sunday night in the same union as Monday morning.
function weeklyUnion(slots){
 const ranges=[];
 for(const {start,end,days} of slots){
  const a=minuteOfDay(start),b=minuteOfDay(end)+(end<=start?dayMinutes:0);
  for(const d of days){
   const from=d*dayMinutes+a,to=d*dayMinutes+b;
   ranges.push([from,Math.min(to,weekMinutes)]);
   if(to>weekMinutes)ranges.push([0,to-weekMinutes]);
  }
 }
 const merged=[];
 for(const range of ranges.sort((a,b)=>a[0]-b[0])){
  const last=merged.at(-1);
  if(last&&range[0]<=last[1])last[1]=Math.max(last[1],range[1]);
  else merged.push(range);
 }
 return merged;
}
// Convert legacy exclusions to access hours for display only. Preserve the original
// schedule fields in editorValue unless the user chooses new hours.
function accessHours(s){
 const slots=[{start:s.start,end:s.end,days:s.days},...(s.extraSlots||[])];
 if(s.scheduleMode!=='block'&&slots.length===1)return s.days.length?slots:[];
 const union=weeklyUnion(slots),ranges=[];
 if(s.scheduleMode==='block'){
  let cursor=0;
  for(const [a,b] of union){
   if(cursor<a)ranges.push([cursor,a]);
   cursor=b;
  }
  if(cursor<weekMinutes)ranges.push([cursor,weekMinutes]);
 }else ranges.push(...union);
 // Join Sunday night and Monday morning before grouping equal windows.
 if(ranges.length>1&&ranges[0][0]===0&&ranges.at(-1)[1]===weekMinutes){
  const first=ranges.shift();
  ranges.at(-1)[1]+=first[1];
 }
 const groups=new Map();
 function add(from,to){
  const start=clockTime(from),end=clockTime(to),key=start+end;
  if(!groups.has(key))groups.set(key,{start,end,days:[]});
  groups.get(key).days.push(Math.floor(from/dayMinutes)%7);
 }
 for(let [from,to] of ranges){
  // The format has no 24:00. Split full days at noon.
  while(to-from>=dayMinutes){
   const midnight=from-from%dayMinutes+dayMinutes;
   if(from%dayMinutes===0){add(from,from+720);add(from+720,midnight)}
   else add(from,midnight);
   from=midnight;
  }
  if(from<to)add(from,to);
 }
 return [...groups.values()].map(slot=>({...slot,days:slot.days.sort((a,b)=>a-b)}));
}
function windowCount(n){
 const tens=n%100;
 return n+' '+(n%10===1&&tens!==11?'окно':n%10>=2&&n%10<=4&&(tens<12||tens>14)?'окна':'окон');
}
function accessPeriod(slots){
 if(!slots.length)return 'Всегда закрыто';
 if(slots.length===1)return slots[0].start+'–'+slots[0].end;
 const ranges=weeklyUnion(slots);
 if(ranges.length===1&&ranges[0][1]===weekMinutes&&ranges[0][0]===0)return 'Всегда открыто';
 return windowCount(slots.length);
}
function resourcePeriod(s){
 const period=accessPeriod(accessHours(s));
 return s.scheduleMode!=='block'&&s.extraSlots?.length&&!period.startsWith('Всегда')
  ?windowCount(1+s.extraSlots.length):period;
}
function scheduleSummary(s){
 if(s.scheduleEnabled===false)return s.limitMinutes?s.limitMinutes+' мин/день':'Без расписания';
 const period=resourcePeriod(s);
 return period.startsWith('Всегда')?period:'Доступ · '+period;
}
function remaining(key){return Math.max(0,Math.ceil(effective(key).limitMinutes*60-total(key)))}
function formatRemaining(seconds){
 const t=Math.max(0,Math.ceil(seconds)),pad=n=>String(n).padStart(2,'0');
 return (t>=3600?Math.floor(t/3600)+':':'')+pad(Math.floor(t/60)%60)+':'+pad(t%60);
}
function counterReady(){
 const u=state.usage;
 return state.backgroundReady && usageIsLive(u) && u.agentLive!==false && u.date===localDay() && !!u.seconds;
}
function tabIssue(){
 const u=state.usage,access=u?.tabAccess||{},connected=u?.browsers||[];
 if(state.platform!=='mac')return connected.length?'':'Нет расширения';
 if(u?.browser&&!connected.includes(u.browser)&&['denied','unavailable'].includes(u.tabStatus))return 'Нет доступа';
 if(connected.length||Object.values(access).some(v=>v==='ok'||v==='allowed'))return '';
 if(Object.keys(access).length)return 'Нет доступа';
 return u?.tabStatus==='checking'?'Подключение…':'Открой браузер';
}
function canShowRemaining(key){
 if(categories[key])return counterReady()&&!categoryIssue(key);
 return counterReady()&&(!key.startsWith('domain:')||!state.rules.enabled||tabIssue()!=='Нет доступа'||!!state.usage.reasons?.[key]);
}
function displayRemaining(key){return canShowRemaining(key)?formatRemaining(remaining(key)):'—'}
function accessWarning(){
 const u=state.usage||{};
 const denied=Object.keys(u.tabAccess||{}).filter(id=>['denied','unavailable'].includes(u.tabAccess[id])&&!u.browsers?.includes(id));
 if(denied.length)return 'Нет доступа к вкладкам: '+denied.map(browserName).join(', ');
 return tabIssue()==='Нет доступа'?'Разрешить доступ к вкладкам':'';
}
function keyList(){return[...categoryKeys(),...state.rules.apps.map(id=>'app:'+id),...state.rules.domains.map(id=>'domain:'+id)]}
function targetType(key){return categories[key]?'По содержанию':key.startsWith('app:')?'Приложение':'Сайт'}
function targetLabels(keys){
 // Include filtered-out targets so a name remains unambiguous in search results.
 const seen=new Set(),duplicates=new Set();
 for(const key of keyList()){
  const name=names(key).toLowerCase();
  if(seen.has(name))duplicates.add(name);
  seen.add(name);
 }
 return keys.map(key=>{
  const name=names(key);
  return [key,name,duplicates.has(name.toLowerCase())?targetType(key):''];
 });
}
function setTargetName(node,name,type){
 if(!type){node.textContent=name;return}
 const text=document.createElement('span'),kind=document.createElement('span');
 text.textContent=name;kind.className='target-kind';kind.textContent=type;
 node.append(text,kind);
}
function siteRulesActive(){
 const r=state.rules;
 return !!(r?.enabled&&r.domains.length&&(r.pauseUntil||0)<=Date.now()/1000);
}
function siteTabs(){
 if(!state.rules.vpnGuard)return {status:'Выкл.'};
 if(!siteRulesActive())return {status:'Ожидает'};
 if(state.backgroundStarting)return {status:'Запуск…'};
 if(!state.backgroundReady)return {status:'Нет связи',problem:'Нет связи со службой'};
 // BrowserGuard has no results outside a restriction or with no browsers open.
 const results=Object.values(state.systemSites?.browserStatus||{});
 if(!results.length)return {status:'Ожидает'};
 if(results.includes('unprotected'))return {status:'Ошибка',problem:'Не удалось защитить браузер'};
 if(results.some(v=>v!=='ok'&&v!=='checking'))return {status:'Нет доступа',problem:'Проверь доступ к браузерам'};
 if(results.includes('checking'))return {status:'Проверяем…',pending:true};
 return {status:'Есть доступ',checked:true};
}
function siteEnforcementIssue(){
 if(!siteRulesActive())return '';
 const tabs=siteTabs(),filter=siteFilter();
 if(tabs.problem)return tabs.problem;
 if(tabs.pending)return 'Проверяю доступ к вкладкам';
 if(tabs.checked&&!filter.ready)return 'Проверяются только вкладки';
 return filter.problem||'';
}
// BrowserGuard uses localized app names. The activity counter and extension use browser ids.
function browserIdentifier(name){
 const token=name.toLowerCase();
 if(/яндекс|yandex/.test(token))return 'yandex';
 return ['safari','chrome','edge','chromium','brave','opera','vivaldi'].find(id=>token.includes(id))||token;
}
function categoryIssue(key){
 const r=state.rules,u=state.usage||{},s=effective(key);
 if(!r.enabled||(r.pauseUntil||0)>Date.now()/1000||!s.scheduleEnabled&&!s.limitMinutes)return '';
 if(!state.backgroundReady||!usageIsLive(u))return 'Нет связи';
 const connected=categoryBrowsers(key);
 if(state.platform==='windows'){
  const active=['chrome','edge'].includes(u.browser)?u.browser:null;
  const matches=id=>active?id===active:['chrome','edge'].includes(id);
  if(connected.some(matches))return '';
  return u.browsers?.some(matches)?'Обнови расширение':'Нужно расширение';
 }
 const statuses=Object.entries(state.systemSites?.browserStatus||{})
  .filter(([name])=>!connected.includes(browserIdentifier(name))).map(([,value])=>value);
 if(s.limitMinutes){
  for(const [id,value] of Object.entries(u.tabAccess||{}))if(!connected.includes(id))statuses.push(value);
  if(u.browser&&!connected.includes(u.browser)&&u.tabStatus)statuses.push(u.tabStatus);
 }
 if(statuses.includes('denied'))return 'Нет доступа к вкладкам';
 if(statuses.some(v=>['failed','unavailable','waiting','unprotected','unsupported'].includes(v)))return 'Проверь браузеры';
 return statuses.includes('checking')?'Проверяю доступ…':'';
}
// A shared site schedule can have hundreds of entries. Keep the inline
// countdown for running apps only, separate from the desktop notifications.
function appCountdown(key){
 const left=key.startsWith('app:')&&state.systemSites?.countdowns?.[key];
 return left>0&&left<=300?left:0;
}
function statusFor(key,left=appCountdown(key)){
 const s=effective(key),site=key.startsWith('domain:');
 if(!state.rules.enabled)return 'Выключено';
 if((state.rules.pauseUntil||0)>Date.now()/1000)return 'Экстренная пауза';
 if(state.backgroundStarting)return 'Запуск…';
 if(!state.backgroundReady||s.limitMinutes&&!counterReady())return 'Нет связи';
 if(categories[key]){const issue=categoryIssue(key);if(issue)return issue}
 if(!s.limitMinutes&&site){const issue=siteEnforcementIssue();if(issue)return issue}
 if(left)return 'До закрытия '+formatRemaining(left);
 if(!scheduleAllows(s))return 'Блокировка по расписанию';
 if(!s.limitMinutes)return s.scheduleEnabled?'По расписанию':'Без ограничений';
 if(remaining(key)===0)return 'Лимит исчерпан';
 const reason=state.usage.reasons?.[key];
 if(reason)return {audio:'Звук в фоне',tab:'Активная вкладка',app:'Активно'}[reason]||'Активно';
 if(site&&tabIssue())return tabIssue();
 return 'На паузе';
}
function usageIsLive(usage,now=Date.now()/1000){return Number.isFinite(usage?.updated)&&now>=usage.updated&&now-usage.updated<5}
function refresh(){
 // An explicit refresh after a save must read a snapshot taken after that save.
 if(loading)return loading.then(refresh);
 loading=readState().finally(()=>{loading=null});
 return loading;
}
async function readState(){
 try{state=await nativeCall('state')}
 catch(error){
  if(!state){setText(document.getElementById('todayList'),error.message);return}
  state={...state,backgroundReady:false,backgroundStarting:false,backgroundMessage:error.message,usage:{}};
 }
 if(document.body?.dataset && document.body.dataset.platform!==state.platform)document.body.dataset.platform=state.platform;
 if(!usageIsLive(state.usage))state.usage={active:[],browsers:[],reasons:{}};
 renderHome();updateConnectionStatus();
 if(document.getElementById('list').classList.contains('on'))renderList();
 if(document.getElementById('editor').classList.contains('on')){
  updateSiteLimitNotice();configureEditorState();updateBudgetHint();
 }
}
const todayRows=new Map();
let todaySignature='';
function todayRow([key,name,type]){
 const row=button('','today-row',()=>edit(key,'home'));
 const span=(css,parent,text='')=>{
  const el=document.createElement('span');el.className=css;el.textContent=text;parent.append(el);return el;
 };
 const picture=span('appicon',row,names(key).slice(0,1).toUpperCase());
 picture.setAttribute('aria-hidden','true');
 const copy=span('today-copy',row),left=span('today-left',copy);
 setTargetName(span('today-name',left),name,type);
 const status=span('today-status',left),label=span('today-label',status);
 const right=span('today-right',copy),value=span('today-value',right),detail=span('today-detail',right);
 span('chevron',copy,'›').setAttribute('aria-hidden','true');
 todayRows.set(key,{row,status,label,value,detail,picture});
 return row;
}
function ruleLabel(key,scope,status,value,detail){
 const change=pendingFor(key);
 return [names(key),targetType(key),scope,'Настроить расписание и таймер',status,value,detail,
  change&&pendingText(change)].filter(Boolean).join('. ');
}
let locking=false,toggling=false,lockError='';
function pendingFor(key){return state.rules.pendingChanges?.[key]}
function changeTime(at){
 return new Date(at*1000).toLocaleString('ru-RU',{day:'numeric',month:'short',hour:'2-digit',minute:'2-digit'});
}
function pendingText(change){
 const label={unlock:'Снятие замка',save:'Правка',remove:'Удаление',reset:'Общие правила'}[change.kind];
 return label+' · '+changeTime(change.at);
}
function pendingSchedule(change){
 const w=change.window;
 if(change.kind!=='save'||!w)return '';
 if(w.scheduleEnabled===false&&!w.limitMinutes)return 'Без ограничений';
 return scheduleSummary(w)+(w.scheduleEnabled!==false&&w.limitMinutes?' · '+w.limitMinutes+' мин/день':'');
}
function changeResult(key,success){
 const change=pendingFor(key);
 if(change)toast(pendingText(change));
 else if(success)toast(success,'success');
}
function showLock(){
 const p=preferences('Замок и правки','lock-page');
 const intro=settingsPart(p,'connection-intro');
 const list=settingsPart(p,'change-list','','div');
 let confirming=false;
 const persist=button('Сохранять после перезагрузки','primary wide',()=>{
  confirming=true;p.sync();cancelPersist.focus();
 });
 const confirmation=settingsPart(p,'buttons persist-confirm','','div');
 const cancelPersist=button('Отмена','secondary',()=>{confirming=false;p.sync();persist.focus()});
 const accept=button('Сохранить замок','primary');
 confirmation.append(cancelPersist,accept);
 settingsAction(p,accept,async()=>{
  if(!confirming)return;
  cancelPersist.disabled=true;
  try{
   await nativeCall('persistLock');
   await refresh();
   if(p.isConnected)p.querySelector('.head .header-link').focus();
  }finally{cancelPersist.disabled=false}
 });
 const release=button('Снять замок через 24 ч','secondary wide release-lock');
 p.append(persist,release);
 const note=settingsPart(p,'settings-note','После снятия замка ограничения останутся включены.');
 settingsAction(p,release,async()=>{
  p.sync();
  await nativeCall('unlock');
  await refresh();
 });
 let signature='';
 p.sync=()=>{
  const pending=Object.entries(state.rules.pendingChanges||{}).sort((a,b)=>a[1].at-b[1].at||a[0].localeCompare(b[0]));
  if(!state.locked&&!pending.length){p.remove();return}
  const canPersist=state.locked&&!state.rules.persistentLock&&!pending.length;
  if(!canPersist)confirming=false;
  confirmation.hidden=!confirming;
  persist.hidden=!canPersist||confirming;
  persist.disabled=!!release.dataset.busy;
  setText(intro,confirming?'Перезагрузка больше не снимет замок. Снять его можно через 24 часа после запроса.':
   !state.locked?'Перед закреплением дождись применения правок или отмени их.':
   (state.rules.persistentLock?'Замок сохраняется после перезагрузки.':'Замок действует до перезагрузки.')+
   ' Ужесточить правила можно сразу, ослабить через 24 часа.');
  release.hidden=confirming||!state.locked||!!pendingFor('unlock');
  note.hidden=confirming||!state.locked;
  const next=JSON.stringify(pending.map(([key,c])=>[key,c.at,c.kind]));
  if(signature===next)return;
  signature=next;list.replaceChildren();list.hidden=!pending.length;
  for(const [key,change] of pending){
   const row=settingsPart(list,'change-row','','div');
   const copy=settingsPart(row,'','','span');
   const title=key==='unlock'?'Снятие замка':names(key);
   settingsPart(copy,'',title,'strong');
   settingsPart(copy,'',key==='unlock'?changeTime(change.at):pendingText(change),'small');
   const detail=pendingSchedule(change);
   if(detail)settingsPart(copy,'',detail,'small');
   const cancel=button('Отменить','header-link');
   cancel.setAttribute('aria-label','Отменить · '+title);row.append(cancel);
   settingsAction(p,cancel,async()=>{
    await nativeCall('cancelChange',{key});
    await refresh();
    if(!p.isConnected)toast('Правка отменена','success');
   });
  }
 };
 p.sync();
}
async function lockAll(){
 if(!state||locking||toggling||document.getElementById('lockAll').disabled)return;
 if(state.locked||Object.keys(state.rules.pendingChanges||{}).length)return showLock();
 locking=true;lockError='';
 try{
  const title=state.rules.enabled?'Закрепить правила?':'Включить и закрепить правила?';
  if(!await confirmDialog(title,'Замок сохранится после перезагрузки. Ослабить правила или снять замок можно через 24 часа после запроса.','Закрепить'))return;
  if(!await chooseInitialGuard())return;
  renderHome();
  const result=await nativeCall('lock');
  await refresh();
  if(result?.notice)toast(result.notice);
 }catch(e){lockError=e.message;await refresh()}
 finally{locking=false;renderHome()}
}
// Show the current or next uninterrupted span. Extend the week at both
// edges so a Sunday night window still starts on Sunday after midnight.
function upcomingAccess(slots,now=new Date()){
 const spans=weeklyUnion(slots);
 if(!spans.length||spans[0][0]===0&&spans[0][1]===weekMinutes)return null;
 if(spans.length>1&&spans[0][0]===0&&spans.at(-1)[1]===weekMinutes){
  const first=spans.shift();
  spans.at(-1)[1]+=first[1];
 }
 const today=(now.getDay()+6)%7;
 const minute=today*dayMinutes+now.getHours()*60+now.getMinutes();
 for(const delta of [-weekMinutes,0,weekMinutes]){
  for(const [a,b] of spans){
   const start=a+delta,end=b+delta;
   if(end<=minute)continue;
   const active=start<=minute,day=Math.floor(start/dayMinutes);
   const name=['Пн','Вт','Ср','Чт','Пт','Сб','Вс'];
   const when=active?'Сейчас открыто':day===today?'Сегодня':day===today+1?'Завтра':name[day%7];
   const long=end-start>=dayMinutes;
   const label=long?when+' · до '+name[Math.floor(end/dayMinutes)%7].toLowerCase():when;
   return {start:clockTime(start+weekMinutes),end:clockTime(end),label};
  }
 }
 return null;
}
function renderSchedule(s){
 const enabled=s.scheduleEnabled,limited=s.limitMinutes>0;
 const slots=enabled?accessHours(s):[],single=slots.length===1;
 const period=enabled?accessPeriod(slots):limited?s.limitMinutes+' мин в день':'Без ограничений';
 const count=!enabled?0:s.scheduleMode==='block'?slots.length:1+(s.extraSlots||[]).length;
 const next=count>1?upcomingAccess(slots):null;
 const span=next||(single?slots[0]:null);
 const days=single?[...new Set(slots[0].days)].sort().join(''):'';
 let detail=next?next.label:!single?'Настроить':
  days==='0123456'?'Каждый день':days==='01234'?'По будням':days==='56'?'По выходным':
  [...days].map(day=>['Пн','Вт','Ср','Чт','Пт','Сб','Вс'][day]).join(', ');
 if(enabled&&limited)detail=(span?detail+' · ':'')+s.limitMinutes+' мин в день';
 setText(document.getElementById('commonTitle'),enabled?'Часы доступа'+(count>1?' · '+windowCount(count):''):'Общие правила');
 const hours=document.getElementById('commonHours');
 if(!span)setText(hours,period);
 else if(hours.textContent!==span.start+'–'+span.end||!hours.firstElementChild){
  const dash=document.createElement('span');
  dash.textContent='–';
  hours.replaceChildren(span.start,dash,span.end);
 }
 setText(document.getElementById('commonDays'),detail);
 hours.classList.toggle('summary',!span);
}
function renderHome(){
 setSky();
 const r=state.rules,keys=keyList(),hasLimit=keys.some(k=>effective(k).limitMinutes>0);
 const paused=(r.pauseUntil||0)>Date.now()/1000;
 const workerDown=state.platform==='mac'&&r.domains.length>0&&(!state.proxyReady||!usageIsLive(state.usage));
 const failed=!state.backgroundReady||workerDown||hasLimit&&!counterReady()||categoryKeys().length>0&&!usageIsLive(state.usage);
 const power=document.getElementById('lockAll');
 const toggle=document.getElementById('togglePower');
 toggle.hidden=!!state.locked;
 // Even with a failed service or an empty list, turning off must stay available.
 toggle.disabled=!!state.locked||locking||toggling||(!r.enabled&&(!keys.length||!!state.backgroundStarting));
 setText(document.getElementById('toggleTitle'),toggling?'Подожди…':state.backgroundStarting&&!r.enabled?'Запуск службы…':r.enabled?'Выключить ограничения':'Включить ограничения');
 toggle.setAttribute('aria-label',r.enabled?'Выключить ограничения':'Включить без закрепления');
 const pending=Object.values(r.pendingChanges||{}),manage=state.locked||pending.length>0;
 power.disabled=locking||toggling||(!manage&&(!keys.length||failed));
 power.classList.toggle('has-changes',pending.length>0);
 const label=manage?'Замок и правки':r.enabled?'Закрепить правила':'Включить и закрепить правила';
 power.title=label;power.setAttribute('aria-label',label);
 const hint=document.getElementById('lockHint');
 const locked=r.persistentLock?'Правила закреплены':'Закреплено до перезагрузки';
 const next=pending.reduce((first,c)=>!first||c.at<first.at?c:first,null);
 setText(hint,next?(next.kind==='unlock'?pendingText(next):'Изменения · '+changeTime(next.at))+(pending.length>1?' · ещё '+(pending.length-1):''):
  state.locked?locked:lockError||(r.enabled?'Ограничения включены':'Ограничения выключены'));
 hint.hidden=!manage&&!lockError;
 document.querySelectorAll('#home .nav-row,#home .icon-button,#calendarOpen,#commonRules').forEach(b=>b.disabled=false);
 document.getElementById('calendarOpen').hidden=state.platform!=='mac';
 document.getElementById('homeAdd').disabled=false;
 renderSchedule(effective('common'));
 const pause=document.getElementById('emergency');
 pause.hidden=!state.locked;pause.disabled=!state.emergencyAvailable;
 setText(pause,paused?'Пауза до '+new Date(r.pauseUntil*1000).toTimeString().slice(0,5):state.emergencyAvailable?'Пауза на 15 мин':
  r.lastPauseAt?'Пауза с '+changeTime(r.lastPauseAt+86400):'Пауза использована');
 const notice=document.getElementById('homeNotice');
 const issue=r.enabled&&!paused?siteEnforcementIssue():'';
 const missing=r.enabled&&keys.some(k=>k.startsWith('domain:')&&effective(k).limitMinutes)?accessWarning():'';
 const serviceError=state.backgroundMessage&&state.backgroundMessage!=='Работает в фоне'?state.backgroundMessage:'';
 const message=state.backgroundStarting?(r.enabled?'Запуск службы…':''):failed?serviceError||(workerDown?'Нет связи с блокировкой сайтов':'Нет связи со счётчиком'):issue||serviceError||missing;
 hint.classList.toggle('active',!!(r.enabled&&keys.length&&!paused&&!failed&&!message&&!lockError));
 notice.hidden=!message;setText(notice,message||'');
 notice.onclick=failed?showSettings:issue?showBrowserSettings:serviceError?showSettings:missing?()=>showCounters(null):()=>edit('common','home');
 const list=document.getElementById('todayList');
 const labels=targetLabels(keys),signature=JSON.stringify(labels);
 if(signature!==todaySignature){
  todaySignature=signature;todayRows.clear();
  list.replaceChildren(...labels.map(todayRow));
  for(const [key,n] of todayRows)icon(key,n.picture);
  if(!keys.length){
   const empty=emptyState('Список пока пуст','Нажми +, чтобы добавить сайт или приложение.','');
   empty.querySelector('.empty-mark').remove();
   list.append(empty);
  }
 }
 for(const [key,n] of todayRows){
  const s=effective(key),left=appCountdown(key),label=statusFor(key,left);
  const inherited=!r.schedules?.[key],scope=inherited?'Общие правила':'Личные правила';
  n.row.classList.toggle('inherited',inherited);
  n.row.classList.toggle('has-changes',!!pendingFor(key));
  n.status.hidden=!categories[key]&&!left&&(!s.limitMinutes||['Выключено','По расписанию','Блокировка по расписанию','На паузе'].includes(label));
  const kind={'Звук в фоне':'audio','Активная вкладка':'play','Активно':'play'}[label]||'';
  if(n.status.dataset.kind!==kind){
   n.status.dataset.kind=kind;n.row.classList.toggle('counting',!!kind);
   n.status.querySelector('svg')?.remove();
   if(kind)n.status.prepend(drawIcon(kind));
  }
  setText(n.label,categories[key]&&['По расписанию','На паузе'].includes(label)?'По содержанию':label);
  const value=s.limitMinutes?displayRemaining(key):inherited?'':s.scheduleEnabled?resourcePeriod(s):'Без ограничений';
  const detail=s.limitMinutes?'из '+s.limitMinutes+' мин':'';
  n.value.parentElement.hidden=!value;
  setText(n.value,value);
  n.value.setAttribute('role',s.limitMinutes?'timer':'presentation');
  n.value.classList.toggle('hours',!s.limitMinutes);
  n.detail.hidden=!detail;
  setText(n.detail,detail);
  n.row.setAttribute('aria-label',ruleLabel(key,scope,label,inherited&&!s.limitMinutes?'':value,s.limitMinutes?'из '+s.limitMinutes+' мин':''));
 }
}
function firstGuardSetup(){
 return state.platform==='mac'&&!state.rules.enabled&&state.rules.domains.length&&state.rules.vpnGuard==null;
}
const guardExplanation='Без доступа к вкладкам Time Back скроет браузер на время запрета.';
const guardPermission='Разреши управление браузерами в macOS. Time Back проверит адреса вкладок и заменит запрещённые страницы заглушкой.';
async function chooseInitialGuard(){
 if(!firstGuardSetup())return true;
 const protect=await confirmDialog('Включить защиту от VPN?',guardExplanation,'Включить','Без защиты',guardPermission);
 if(protect===null)return false;
 await nativeCall('vpnGuard',{enabled:protect});
 return true;
}
async function togglePower(){
 if(!state||state.locked||toggling||locking)return;
 const enabled=!state.rules.enabled;
 if(enabled&&!keyList().length)return toast('Сначала добавь сайт или приложение');
 toggling=true;lockError='';renderHome();
 try{
  if(!await chooseInitialGuard())return;
  const result=await nativeCall('toggle',{enabled});
  await refresh();
  if(result?.notice)toast(result.notice);
 }catch(e){await refresh();toast(e.message,'error')}
 finally{toggling=false;renderHome()}
}
// Keep cinema icons local even on launch, before anyone has opened the catalog.
const cinemaSites=['kinopoisk.ru','ivi.ru','okko.tv','wink.ru','more.tv','start.ru','premier.one','kion.ru','amediateka.ru','netflix.com'];
function siteCovered(host,domains){
 return domains.some(rule=>{
  const domain=rule.replace(/^\*\./,'');
  return domain==='*'||host===domain||host.endsWith('.'+domain);
 });
}
async function icon(key,container){
 if(categories[key]){container.replaceChildren(drawIcon(categories[key].id));container.classList.add('category-mark');return}
 if(key.startsWith('domain:')&&siteCovered(key.slice(7).toLowerCase(),cinemaSites)){
  container.textContent=key.slice(7).replace(/^\*\./,'').slice(0,1).toUpperCase();return;
 }
 const local=key.startsWith('domain:')&&knownSites[key.slice(7)]?.[1];
 if(!iconCache.has(key))iconCache.set(key,local?Promise.resolve('assets/'+local+'.svg'):
  nativeCall('icon',{key}).then(result=>result.data).catch(()=>null));
 const image=await iconCache.get(key);
 if(image&&container.isConnected){let img=document.createElement('img');img.src=image;img.alt='';container.replaceChildren(img)}
}
let listSignature='', rowNodes=new Map();
function emptyState(title,copy,mark='◎'){let box=document.createElement('div');box.className='empty-state';let badge=document.createElement('span');badge.className='empty-mark';badge.textContent=mark;let heading=document.createElement('h3');heading.textContent=title;let sub=document.createElement('p');sub.textContent=copy;box.append(badge,heading,sub);return box}
function setText(node,value){if(node.textContent!==value)node.textContent=value}
function renderList(){
 if(!state)return;
 document.querySelector('.preset-trigger').hidden=currentFilter!=='all';
 const add=document.getElementById('addButton');
 add.setAttribute('aria-haspopup',currentFilter==='all'?'menu':'dialog');if(currentFilter!=='all')add.removeAttribute('aria-expanded');
 setText(document.getElementById('addButton'),currentFilter==='site'?'Добавить сайт':currentFilter==='app'?'Добавить приложение':'Добавить');
 document.getElementById('searchInput').placeholder=currentFilter==='site'?'Найти сайт':currentFilter==='app'?'Найти приложение':'Найти приложение или сайт';
 const query=document.getElementById('searchInput').value.toLowerCase().trim();
 const all=keyList();
 const keys=all.filter(k=>(currentFilter==='all'||k.startsWith('app:')===(currentFilter==='app'))&&((categories[k]?names(k)+' '+categories[k].description:names(k)).toLowerCase().includes(query)||k.toLowerCase().includes(query)));
 document.querySelectorAll('[data-filter]').forEach(b=>{b.setAttribute('aria-pressed',String(b.dataset.filter===currentFilter));let type=b.dataset.filter,n=type==='all'?all.length:type==='app'?state.rules.apps.length:all.length-state.rules.apps.length;setText(b,({all:'Все',app:'Приложения',site:'Сайты'}[type])+' · '+n)});
 const labels=targetLabels(keys),signature=JSON.stringify(labels);
 const list=document.querySelector('#list .items');
 if(signature!==listSignature){
  listSignature=signature;list.replaceChildren();rowNodes.clear();
  if(!keys.length)list.append(emptyState(query?'Ничего не найдено':currentFilter==='site'?'Сайтов пока нет':currentFilter==='app'?'Приложений пока нет':'Больше времени для себя',query?'Попробуй другое название':currentFilter==='site'?'Добавь адрес сайта, который хочешь ограничить.':currentFilter==='app'?'Добавь приложение или игру.':'Добавь то, на что хочешь тратить меньше времени.',query?'⌕':'◷'));
  for(const [key,label,type] of labels){
   let wrapper=document.createElement('div');wrapper.className='target-row';
   let row=document.createElement('button');row.className='item';row.onclick=()=>edit(key);
   const remove=button('','row-remove',event=>targetMenu(key,event.currentTarget));remove.append(drawIcon('more'));remove.setAttribute('aria-label','Действия: '+names(key));
   let picture=document.createElement('span');picture.className='appicon';picture.textContent=key.startsWith('domain:')?'◎':names(key).slice(0,1);
   let text=document.createElement('span');text.style.minWidth='0';let name=document.createElement('span');name.className='name';setTargetName(name,label,type);name.style.wordBreak='break-word';
   let sub=document.createElement('div');sub.className='sub';let track=document.createElement('div');track.className='track';let fill=document.createElement('span');track.append(fill);text.append(name,sub,track);
   let right=document.createElement('span');right.className='remaining';right.style.flexShrink='0';let value=document.createElement('span'),detail=document.createElement('small');right.append(value,detail);
   row.append(picture,text,right);wrapper.append(row,remove);list.append(wrapper);rowNodes.set(key,{row,sub,track,fill,right,value,detail,remove});icon(key,picture);
  }
 }
 for(const key of keys){const n=rowNodes.get(key),s=effective(key),personal=!!state.rules.schedules?.[key],scope=personal?'Личные правила':'Общие правила';
  setText(n.sub,statusFor(key));n.track.hidden=!s.limitMinutes;n.remove.title='Действия';
  n.remove.classList.toggle('has-changes',!!pendingFor(key));
  if(s.limitMinutes){setText(n.value,displayRemaining(key));setText(n.detail,(personal?'Личные':'Общие')+' · '+s.limitMinutes+' мин');n.detail.hidden=false;n.track.hidden=!canShowRemaining(key);n.fill.style.width=Math.max(0,100-total(key)/(s.limitMinutes*60)*100)+'%';n.right.style.fontSize=''}
  else{setText(n.value,personal?scheduleSummary(s).split(' · ').at(-1):scope);n.detail.hidden=false;setText(n.detail,personal?scope:'Расписание и таймер');n.right.style.fontSize='12px'}
  n.row.setAttribute('aria-label',ruleLabel(key,scope,n.sub.textContent,personal||s.limitMinutes?n.value.textContent:'',s.limitMinutes?'из '+s.limitMinutes+' мин':''));
 }
}

function setFilter(b){closeAddMenu(false);currentFilter=b.dataset.filter;document.querySelectorAll('[data-filter]').forEach(x=>{x.classList.toggle('selected',x===b);x.setAttribute('aria-pressed',String(x===b))});listSignature='';renderList()}function filter(){listSignature='';renderList()}
function setSwitch(button,value){button.setAttribute('aria-checked',String(value))}function toggleSwitch(button){setSwitch(button,button.getAttribute('aria-checked')!=='true')}function toggleSection(button,id){toggleSwitch(button);document.getElementById(id).hidden=button.getAttribute('aria-checked')!=='true';if(id==='budgetPanel')document.getElementById('audioPanel').style.display=current?.startsWith('domain:')&&button.getAttribute('aria-checked')==='true'?'block':'none';updateSiteLimitNotice()}
const maxEditorSlots=8;
let editorSource=null,initialSlots='',specialSchedule=false;
let editorOrigin='list',editorTrigger=null,addition=null;
function originalHours(key){
 const source=addition?.windows[key]||state.rules.schedules?.[key]||state.rules;
 const {start,end,days,scheduleEnabled}=source;
 const hours={start,end,days,scheduleEnabled:scheduleEnabled!==false};
 for(const field of ['scheduleMode','extraSlots'])if(source[field]!=null)hours[field]=source[field];
 return hours;
}
function showSchedule(slots){
 specialSchedule=!slots.length||slots.length>maxEditorSlots;
 const info=document.getElementById('scheduleInfo'),preview=document.getElementById('accessPreview');
 info.hidden=!specialSchedule;
 document.getElementById('scheduleFields').hidden=specialSchedule;
 preview.open=false;
 document.getElementById('slots').replaceChildren();
 if(specialSchedule){
  const period=accessPeriod(slots);
  preview.hidden=period.startsWith('Всегда');
  setText(document.getElementById('scheduleExplanation'),preview.hidden?period+'.':
   'Сохранено несколько интервалов. Можно заменить их новым расписанием.');
  setText(document.getElementById('accessTimes'),slots.map(({start,end,days})=>
   start+'–'+end+' · '+days.map(d=>['Пн','Вт','Ср','Чт','Пт','Сб','Вс'][d]).join(', ')).join('\n'));
 }else{
  for(const slot of slots)appendSlot(slot);
 }
 updateSlotRows();
}
function replaceSchedule(){
 if(editorReadOnly()||editorSaving)return;
 showSchedule([{start:'19:30',end:'20:00',days:[0,1,2,3,4,5,6]}]);
 document.querySelector('#slots input').focus();
}
function appendSlot(slot){
 const row=document.getElementById('slotTemplate').content.firstElementChild.cloneNode(true);
 row.querySelectorAll('.time-row input').forEach((input,i)=>{
  input.value=i?slot.end:slot.start;
  input.oninput=()=>updateEditorScheduleHint(row);
 });
 row.querySelectorAll('.days button').forEach((button,i)=>{
  const select=value=>{
   button.classList.toggle('unselected',!value);
   button.setAttribute('aria-pressed',String(value));
  };
  select(slot.days.includes(i));
  button.onclick=()=>{
   select(button.classList.contains('unselected'));
   updateEditorScheduleHint(row);
  };
 });
 const remove=row.querySelector('.slot-remove');
 remove.append(drawIcon('trash'));
 remove.onclick=()=>{
  if(editorReadOnly()||editorSaving)return;
  const next=row.nextElementSibling||row.previousElementSibling;
  if(!next)return;
  row.remove();
  updateSlotRows();
  focusSlot(next);
 };
 document.getElementById('slots').append(row);
 return row;
}
function readSlot(row){
 const [start,end]=row.querySelectorAll('.time-row input');
 const days=[...row.querySelectorAll('.days button')].flatMap((b,i)=>b.classList.contains('unselected')?[]:[i]);
 return {start:start.value,end:end.value,days};
}
function slotRows(){return [...document.querySelectorAll('#slots > .slot')]}
function focusSlot(row){
 row.scrollIntoView({block:'nearest'});
 (row.querySelector('[aria-invalid=true]')||row.querySelector('input')).focus({preventScroll:true});
}
function updateSlotRows(){
 const rows=slotRows(),multiple=rows.length>1;
 document.getElementById('editor').toggleAttribute('data-multiple',multiple);
 rows.forEach((row,i)=>{
  const label='Окно '+(i+1),suffix=i?String(i+1):'';
  row.setAttribute('aria-label',multiple?label:'Часы доступа');
  row.querySelector('.slot-head').hidden=!multiple;
  setText(row.querySelector('.slot-label'),label);
  const remove=row.querySelector('.slot-remove');
  remove.setAttribute('aria-label',remove.title='Удалить окно '+(i+1));
  row.querySelector('.slot-note').id='slotNote'+suffix;
  row.querySelector('.daylight').id='daylight'+suffix;
  updateSlotHint(row);
 });
 updateSlotsNote();
 updateSlotActions();
}
function updateSlotActions(){
 const rows=slotRows(),locked=editorReadOnly();
 const add=document.getElementById('addSlot');
 add.hidden=locked||rows.length>=maxEditorSlots;
 for(const row of rows)row.querySelector('.slot-remove').hidden=locked||rows.length<2;
 document.querySelector('#scheduleInfo button').hidden=locked;
}
function unionMinutes(slots){return weeklyUnion(slots).reduce((sum,[a,b])=>sum+b-a,0)}
function nextSlot(slots){
 // Prefer a free half hour on the same weekdays, with a break after the previous window.
 const last=slots.at(-1),first=Math.ceil(minuteOfDay(last.end)/30)*30+60;
 const total=unionMinutes(slots);
 const candidate=i=>({start:clockTime(first+i),end:clockTime(first+i+30),days:last.days});
 for(let i=0;i<dayMinutes;i+=30){
  const slot=candidate(i);
  if(unionMinutes([...slots,slot])===total+30*slot.days.length)return slot;
 }
 return candidate(0);
}
function addSlot(){
 if(editorReadOnly()||editorSaving||specialSchedule||!validEditor())return;
 const rows=slotRows();
 if(!rows.length||rows.length>=maxEditorSlots)return;
 const row=appendSlot(nextSlot(rows.map(readSlot)));
 updateSlotRows();
 focusSlot(row);
}
function returnFromEditor(){
 addition=null;
 show(editorOrigin);
 if(editorTrigger?.isConnected)editorTrigger.focus({preventScroll:true});
}
// A queued change can take effect in the background while this editor is open.
// Never silently replace the new active rule with a draft based on its old value.
let editorSnapshot='';
function activeSnapshot(key){
 const s=effective(key);
 return JSON.stringify([!!state.rules.schedules?.[key],s.scheduleEnabled,s.scheduleMode,
  s.limitMinutes,s.backgroundAudio,[s,...s.extraSlots].map(slot=>[slot.start,slot.end,slot.days])]);
}
function editorReadOnly(){
 return !addition&&!!editorSnapshot&&(
  current!=='common'&&!keyList().includes(current)||editorSnapshot!==activeSnapshot(current));
}
function beginAddition(draft,origin){
 addition={...draft,windows:{}};
 const picker=document.getElementById('draftPicker');
 picker.replaceChildren(...draft.keys.map((key,i)=>{
  const option=document.createElement('option');
  option.value=key;
  option.textContent=(i+1)+' из '+draft.keys.length+' · '+(draft.names?.[key]||names(key));
  return option;
 }));
 edit(draft.keys[0],origin);
}
function keepDraft(){
 if(!validEditor())return false;
 if(editorDirty())addition.windows[current]=editorValue();
 return true;
}
function switchDraft(picker){
 if(!addition||editorSaving||!keepDraft()){picker.value=current;return}
 const trigger=editorTrigger;
 edit(picker.value,editorOrigin);
 editorTrigger=trigger;
 picker.focus();
}
function updateBudgetHint(){
 const hint=current==='common'?'Лимит для каждого элемента отдельно.':
  !counterReady()?'Остаток недоступен. Проверь фоновую службу.':
  categories[current]&&categoryIssue(current)?'Остаток недоступен. '+categoryIssue(current)+'.':
  !canShowRemaining(current)?'Остаток недоступен. Проверь доступ к вкладкам.':
  'Сегодня осталось '+formatRemaining(budget*60-total(current));
 setText(document.getElementById('budgetHint'),hint);
}
function jumpToBudget(){
 const toggle=document.getElementById('budgetSwitch');
 const target=toggle.disabled?document.getElementById('budgetHeading'):toggle;
 target.scrollIntoView({block:'center'});
 target.focus({preventScroll:true});
}
function edit(key,origin=key==='common'?'home':'list'){
 if(!state)return;
 editorOrigin=origin;editorTrigger=document.activeElement;
 current=key;const s=addition?.windows[key]||effective(key);budget=s.limitMinutes||30;
 editorSnapshot=activeSnapshot(key);
 const picker=document.getElementById('draftPicker');
 picker.hidden=!addition||addition.keys.length<2;
 if(addition)picker.value=key;
 editorSource=originalHours(key);
 const title=document.getElementById('editorTitle');
 title.textContent=title.title=picker.hidden?(categories[key]?.name||addition?.names?.[key]||names(key)):'Новые правила';
 setText(document.getElementById('editorScope'),categories[key]?categories[key].scope:addition?
  (picker.hidden?'':'Выбери, что настроить отдельно.'):
  key==='common'?'Для всех без личного расписания.':
  state.locked?targetType(key)+(state.rules.schedules?.[key]?' · Личные правила':' · Общие правила'):
  state.rules.schedules?.[key]?'Личные правила':'Общие правила');
 document.getElementById('editorScope').hidden=!categories[key]&&!!addition&&picker.hidden;
 const toggles=document.querySelectorAll('#editor .switch');
 setSwitch(toggles[0],s.scheduleEnabled);setSwitch(toggles[1],s.limitMinutes>0);setSwitch(toggles[2],s.backgroundAudio);
 document.getElementById('budgetPanel').hidden=!s.limitMinutes;
 document.getElementById('hoursPanel').hidden=!s.scheduleEnabled;
 document.getElementById('audioPanel').style.display=key.startsWith('domain:')&&s.limitMinutes?'block':'none';
 // A union is for enforcement, not editing. Keep overlapping, adjacent and
 // differently ordered allow windows separable, even when they cover a full week.
 const slots=s.scheduleMode==='block'?accessHours(s):
  s.days.length?[{start:s.start,end:s.end,days:s.days},...(s.extraSlots||[])]:[];
 showSchedule(slots);
 initialSlots=JSON.stringify(slotRows().map(readSlot));
 selectBudget(budget);

 const common=effective('common');
 document.getElementById('commonSummary').textContent=scheduleSummary(common)+(common.limitMinutes&&common.scheduleEnabled?' · '+common.limitMinutes+' мин/день':'');
 editorBaseline=JSON.stringify(editorValue());configureEditorState();show('editor');
 document.querySelector('.settings-scroll').scrollTop=0;
 document.querySelector('#editor .back').focus?.();
 updateSiteLimitNotice();
}
function setBudget(button,n){
 budget=n;
 document.querySelectorAll('.budget button').forEach(b=>{
  b.classList.toggle('selected',b===button);
  b.setAttribute('aria-pressed',String(b===button));
 });
 updateBudgetHint();
}
function selectBudget(minutes){
 const options=document.querySelectorAll('.budget button');
 const index=[15,30,60].indexOf(minutes);
 options[3].textContent=index<0?minutes+' мин':'Свой';
 setBudget(options[index<0?3:index],minutes);
}
async function customBudget(){
 const validate=value=>{
  const minutes=Number(value);
  return value&&(!Number.isInteger(minutes)||minutes<1||minutes>1440)?'Укажи целое число от 1 до 1440.':'';
 };
 const value=await inputDialog('Лимит в день','От 1 до 1440 минут',String(budget),'number',null,validate);
 if(value!==null)selectBudget(Number(value));
}
let editorBaseline=null,editorSaving=false;
function editorValue(){
 const switches=document.querySelectorAll('#editor .switch'),scheduleEnabled=switches[0].getAttribute('aria-checked')==='true';
 const slots=slotRows().map(readSlot);
 // A timer change preserves legacy hours, including omitted mode and the original day order.
 const source=editorSource||originalHours(current);
 const changed=JSON.stringify(slots)!==initialSlots;
 const edited=slots.length&&((changed&&(scheduleEnabled||!slots.some(slotIssue)))||
  (scheduleEnabled&&!source.scheduleEnabled&&source.scheduleMode!=='block'));
 const schedule=edited?{...slots[0],extraSlots:slots.slice(1),scheduleMode:'allow'}:source;
 let value={...schedule,scheduleEnabled,
   limitMinutes:switches[1].getAttribute('aria-checked')==='true'?budget:0,backgroundAudio:switches[2].getAttribute('aria-checked')==='true'};
 if(current==='common'){if(state.rules.backgroundAudio===undefined)delete value.backgroundAudio;else value.backgroundAudio=state.rules.backgroundAudio}
 if(categories[current])delete value.backgroundAudio;
 return value;
}
function editorDirty(){return editorBaseline!==null&&JSON.stringify(editorValue())!==editorBaseline}
function configureEditorState(){
 const locked=editorReadOnly();
 updateSlotActions();
 document.querySelectorAll('#editor input, #editor .switch, #hoursPanel button, #editor .budget button, #draftPicker').forEach(e=>e.disabled=locked||editorSaving);
 const save=document.querySelector('#editor .header-link');
 setText(save,locked?'Готово':addition?addition.keys.length>1?'Закрепить все':'Закрепить':'Сохранить');
 save.disabled=editorSaving;
 document.querySelector('#editor .back').disabled=editorSaving;
 const reset=document.querySelector('#editor .foot button');
 reset.hidden=locked||!!addition||!state.rules.schedules?.[current];reset.disabled=locked||editorSaving;
 document.querySelector('#editor .foot').hidden=reset.hidden;
 const notice=document.getElementById('editorLockNotice');
 const pending=!addition&&pendingFor(current);
 notice.hidden=!locked&&!state.locked&&!pending;
 setText(notice,locked?'Правила изменились. Открой их заново.':
  pending?'Сохранение заменит отложенную правку.':
  addition?'После добавления ослабить правило можно через 24 ч.':
  'Строже — сразу. Больше доступа — через 24 ч.');
 document.getElementById('pendingRule').hidden=!pending;
 document.getElementById('cancelRule').disabled=editorSaving;
 if(pending)setText(document.getElementById('pendingSummary'),[pendingText(pending),pendingSchedule(pending)].filter(Boolean).join('\n'));
}
async function cancelRule(){
 if(editorSaving||!pendingFor(current))return;
 editorSaving=true;configureEditorState();
 try{
  await nativeCall('cancelChange',{key:current});
  await refresh();
  toast('Правка отменена','success');
 }catch(e){toast(e.message,'error')}
 finally{editorSaving=false;configureEditorState();document.querySelector('#editor .back').focus()}
}
function slotIssue(slot){
 if(!slot.start||!slot.end)return 'Укажи начало и конец интервала.';
 if(slot.start===slot.end)return 'Начало и конец должны отличаться.';
 if(!slot.days.length)return 'Выбери хотя бы один день.';
 return '';
}
function updateSlotHint(row){
 const s=readSlot(row),issue=slotIssue(s),note=row.querySelector('.slot-note');
 const strip=row.querySelector('.daylight');
 strip.hidden=!!issue;
 if(!issue){
  strip.style.setProperty('--from',minuteOfDay(s.start)/dayMinutes*100+'%');
  strip.style.setProperty('--to',minuteOfDay(s.end)/dayMinutes*100+'%');
  strip.classList.toggle('overnight',s.start>s.end);
 }
 setText(note,issue||(s.start>s.end?'До '+s.end+' следующего дня.':''));
 note.classList.toggle('error',!!issue);note.hidden=!note.textContent;
 for(const field of row.querySelectorAll('input, .days button')){
  field.setAttribute('aria-describedby',note.id);
  field.setAttribute('aria-invalid',String(!!issue&&(field.matches('input')?(!s.start||!s.end||s.start===s.end):!s.days.length)));
 }
}
function updateSlotsNote(){
 const slots=slotRows().map(readSlot),note=document.getElementById('slotsNote');
 const hints=[];
 if(slots.length>1&&!slots.some(slotIssue)){
  const minutes=unionMinutes(slots);
  if(minutes===weekMinutes)hints.push('Окна открывают доступ на всю неделю.');
  else if(minutes<slots.reduce((total,s)=>total+unionMinutes([s]),0))hints.push('Пересекающиеся окна объединяются.');
  if(slots.length===maxEditorSlots&&!editorReadOnly())hints.push('До '+maxEditorSlots+' окон в расписании.');
 }
 setText(note,hints.join(' '));note.hidden=!hints.length;
}
function updateEditorScheduleHint(row){
 updateSlotHint(row);
 updateSlotsNote();
}
function validEditor(){
 if(specialSchedule||document.getElementById('hoursPanel').hidden)return true;
 const invalid=slotRows().find(row=>slotIssue(readSlot(row)));
 if(!invalid)return true;
 updateEditorScheduleHint(invalid);
 focusSlot(invalid);
 return false;
}
async function leaveEditor(){
 if(editorSaving)return false;
 const dirty=editorDirty()||(addition&&Object.keys(addition.windows).length);
 if(!editorReadOnly()&&dirty&&!await confirmDialog('Выйти без сохранения?',addition?'Новые правила не добавятся.':'Останутся прежние настройки.','Выйти','Остаться'))return false;
 returnFromEditor();return true;
}
async function savePreview(){
 if(editorSaving)return;
 if(editorReadOnly()||!addition&&editorBaseline!==null&&!editorDirty()){returnFromEditor();return}
 if(addition){
  if(!keepDraft())return;
  for(const key of addition.keys){
   const rule=addition.windows[key]||effective(key);
   if(!rule.scheduleEnabled&&!rule.limitMinutes){
    if(key!==current)edit(key,editorOrigin);
    return toast('Выбери часы доступа или дневной лимит','error');
   }
  }
 }else if(!validEditor())return;
 const key=current,window=editorValue(),draft=addition;
 editorSaving=true;configureEditorState();
 try{
  const result=draft?await nativeCall('commitAddition',{id:draft.id,windows:draft.windows}):await nativeCall('saveTarget',{key,window});
  editorBaseline=JSON.stringify(window);
  await refresh();
  returnFromEditor();
  if(draft){
   const target=draft.keys[0];
   const row=editorOrigin==='home'?todayRows.get(target)?.row:rowNodes.get(target)?.row;
   row?.focus();
   toast(result?.notice||'Новые правила закреплены',result?.notice?'info':'success');
  }else if(state.locked||pendingFor(key))changeResult(key,'Правило обновлено');
 }catch(e){toast(e.message,'error')}
 finally{editorSaving=false;configureEditorState()}
}
async function resetCommon(){
 if(editorReadOnly()||editorSaving)return;
 const key=current,trigger=editorTrigger;
 editorSaving=true;configureEditorState();
 try{
  await nativeCall('resetTarget',{key});
  await refresh();
 }catch(e){toast(e.message,'error');return}
 finally{editorSaving=false;configureEditorState()}
 edit(key,editorOrigin);editorTrigger=trigger;
 changeResult(key,'Применены общие правила');
}
async function emergencyPause(){
 if(!state.locked||!state.emergencyAvailable)return;
 const note=keyList().some(key=>effective(key).limitMinutes>0)?
  'Следующая пауза через 24 часа. Лимит продолжит расходоваться.':'Ограничения вернутся через 15 минут. Следующая пауза через 24 часа.';
 if(await confirmDialog('Пауза на 15 минут?',note,'Взять паузу')){
  try{await nativeCall('emergency');await refresh()}catch(e){toast(e.message,'error')}
 }
}
const iconPaths={more:'M5 12h.01M12 12h.01M19 12h.01',trash:'M3 6h18M9 6V3h6v3M5 6l1 15h12l1-15M10 10v7M14 10v7',lock:'M7 10V7a5 5 0 0 1 10 0v3M5 10h14v11H5zM12 14v3',clock:'M12 8v4l3 2',browser:'M3 4h18v16H3zM3 9h18M7 6.5h.01M10 6.5h.01',check:'m5 12 4 4L19 6',arrow:'m9 5 7 7-7 7'};
iconPaths.audio='M3 9h4l5-4v14l-5-4H3zM16 9a5 5 0 0 1 0 6M19 6a9 9 0 0 1 0 12';
iconPaths.play='M6 4l13 8L6 20z';
iconPaths.series='M8 3h8M5 6h14M5 9h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2ZM10.5 12.5l4 2.5-4 2.5Z';
iconPaths.plus='M5 12h14M12 5v14';
Object.assign(iconPaths,{
 window:'M3 5a2 2 0 0 1 2-2h4v7H3zM14 3h5a2 2 0 0 1 2 2v5h-7zM3 14h6v7H5a2 2 0 0 1-2-2zM14 14h7v5a2 2 0 0 1-2 2h-5z',
 safari:'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0ZM17 7l-3.1 6.9L7 17l3.1-6.9zM10.1 10.1l3.8 3.8',
 chrome:'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0ZM16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0ZM12 8h9M8.5 14 4 6.2M15.5 14 11 22',
 yandex:'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0ZM8.1 6.6l3.9 6.2 3.9-6.2M12 12.8V18',
 edge:'M2.2 13A9.9 9.9 0 0 1 22 12c0 3-4.1 3.8-7 2.4 3.2-5.8-7.5-9.7-12.8-1.4ZM20.2 17.4A9.9 9.9 0 0 1 2.5 15C3.6 12 6.8 10.3 10 11c-2.6 5.2 4.9 9.1 10.2 6.4Z'
});
function drawIcon(kind){const ns='http://www.w3.org/2000/svg',svg=document.createElementNS(ns,'svg');svg.setAttribute('viewBox','0 0 24 24');svg.setAttribute('aria-hidden','true');svg.setAttribute('fill','none');svg.setAttribute('stroke','currentColor');svg.setAttribute('stroke-width','1.6');svg.setAttribute('stroke-linecap','round');svg.setAttribute('stroke-linejoin','round');if(kind==='clock'){const c=document.createElementNS(ns,'circle');c.setAttribute('cx','12');c.setAttribute('cy','12');c.setAttribute('r','9');svg.append(c)}const path=document.createElementNS(ns,'path');path.setAttribute('d',iconPaths[kind]||iconPaths.browser);svg.append(path);return svg}
function overlay(title){
 dismissToast();
 document.querySelector('.overlay')?.remove();let panel=document.createElement('section');panel.className='overlay';panel.setAttribute('role','dialog');panel.setAttribute('aria-modal','true');panel.setAttribute('aria-label',title);panel.tabIndex=-1;
 const previous=document.activeElement;document.querySelectorAll('.screen').forEach(e=>e.inert=true);
 panel.addEventListener('keydown',e=>{if(e.key==='Escape'&&panel.classList.contains('settings-page')){e.preventDefault();panel.remove()}});
 const remove=panel.remove.bind(panel);panel.remove=()=>{remove();document.querySelectorAll('.screen').forEach(e=>e.inert=false);if(previous?.isConnected)previous.focus()};
 panel.addEventListener('keydown',event=>{
  if(event.key!=='Tab')return;
  const controls=[...panel.querySelectorAll('button,input,select,summary')].filter(e=>!e.disabled&&e.tabIndex>=0&&e.offsetParent!==null);
  if(!controls.length){event.preventDefault();return}
  const first=controls[0],last=controls.at(-1);
  if(document.activeElement===panel||document.activeElement===(event.shiftKey?first:last)){
   event.preventDefault();
   (event.shiftKey?last:first).focus();
  }
 });
 let heading=document.createElement('h3');heading.textContent=title;panel.append(heading);document.querySelector('.device').append(panel);panel.focus();return panel;
}
function button(text,css,handler){let b=document.createElement('button');b.type='button';b.textContent=text;b.className=css;b.onclick=handler;return b}
function confirmDialog(title,text,action,alternative='Отмена',permission=''){return new Promise(resolve=>{
 const p=overlay(title);p.classList.add('input-sheet','confirm-sheet');
 const shade=document.createElement('div');shade.className='dialog-shade';p.before(shade);
 const originalRemove=p.remove.bind(p);p.remove=()=>{shade.remove();originalRemove()};
 const finish=result=>{p.remove();resolve(result)};
 const copy=settingsPart(p,'confirm-copy',text);copy.id='confirmCopy';p.setAttribute('aria-describedby',copy.id);
 if(permission){
  const details=settingsPart(p,'more-info','','details');
  settingsPart(details,'','Зачем нужен доступ','summary');
  settingsPart(details,'',permission);
 }
 const actions=settingsPart(p,'buttons','','div');
 const cancel=button(alternative,'secondary',()=>finish(false));
 actions.append(cancel,button(action,'primary',()=>finish(true)));
 shade.onclick=()=>finish(null);
 p.addEventListener('keydown',e=>{if(e.key==='Escape'){e.preventDefault();finish(null)}});
 cancel.focus();
})}

function inputDialog(title,hint,value='',type='text',submit=null,validate=null){return new Promise(resolve=>{
 const p=overlay(title);p.classList.add('input-sheet');
 const shade=document.createElement('div');shade.className='dialog-shade';p.before(shade);
 const originalRemove=p.remove.bind(p);p.remove=()=>{shade.remove();originalRemove()};
 const copy=document.createElement('p');copy.textContent=hint;
 const input=document.createElement('input');input.type=type;input.value=value;input.placeholder=type==='text'?'youtube.com':'';input.setAttribute('aria-label',title);
 const error=document.createElement('p');error.className='field-error';error.setAttribute('role','alert');error.hidden=true;
 const actions=document.createElement('div');actions.className='buttons';let busy=false,done=false;
 const finish=value=>{if(done)return;done=true;p.remove();resolve(value)};
 const cancel=button('Отмена','secondary',()=>{if(!busy)finish(null)});
 const save=button(submit?(state.locked?'Далее':'Добавить сайт'):'Готово','primary',async()=>{
  if(busy||!input.value.trim())return;if(validate&&validate(input.value)){error.textContent=validate(input.value);error.hidden=false;input.setAttribute('aria-invalid','true');return;}busy=true;save.disabled=true;cancel.disabled=true;input.disabled=true;error.hidden=true;
  try{if(submit)await submit(input.value.trim());finish(input.value.trim())}catch(e){error.textContent=e.message;error.hidden=false;input.focus()}finally{busy=false;cancel.disabled=false;input.disabled=false;save.disabled=!input.value.trim();if(!done)input.focus()}
 });save.disabled=!value.trim();input.oninput=()=>{const message=validate?validate(input.value):'';save.disabled=!input.value.trim()||!!message;error.textContent=message;error.hidden=!message;input.setAttribute('aria-invalid',String(!!message))};
 input.onkeydown=e=>{if(e.key==='Enter'){e.preventDefault();save.click()}};
 p.addEventListener('keydown',e=>{if(e.key==='Escape'&&!busy){e.preventDefault();finish(null)}});shade.onclick=()=>{if(!busy)finish(null)};
 actions.append(cancel,save);p.append(copy,input,error,actions);input.focus();
})}

function addKind(filter){return filter==='site'?'site':filter==='app'?'app':'choice'}
async function afterAddition(before,result){
 document.getElementById('searchInput').value='';
 if(result?.draft)return beginAddition(result.draft,document.getElementById('home').classList.contains('on')?'home':'list');
 await refresh();
 const added=keyList().find(k=>!before.has(k));
 if(added){
  const home=document.getElementById('home').classList.contains('on');
  const row=home?todayRows.get(added)?.row:rowNodes.get(added)?.sub.closest('button');
  row?.focus();
 }
 if(result?.notice)toast(result.notice);
 else if(added&&state.locked)toast('Правила закреплены','success');
}
let pickingApp=false;
async function addApp(){
 if(pickingApp)return;
 pickingApp=true;
 const before=new Set(keyList());
 try{await afterAddition(before,await nativeCall('pickApps'))}catch(e){toast(e.message,'error')}
 finally{pickingApp=false}
}
function addSite(address='',returnCategory=null){
 const panel=overlay('Добавить сайт');
 panel.classList.add('site-picker');
 panel.replaceChildren(document.getElementById('sitePicker').content.cloneNode(true));
 const cancel=panel.querySelector('.header-link'),form=panel.querySelector('form');
 const input=form.querySelector('input'),submit=form.querySelector('button');
 const error=panel.querySelector('.field-error'),list=panel.querySelector('.site-categories');
 let busy=false;
 input.value=address;
 input.title='Домен включает поддомены. * — все сайты.';
 if(state.locked)submit.textContent='Далее';
 const validate=(message=siteInputError(input.value))=>{
  error.textContent=message;error.hidden=!message;
  input.setAttribute('aria-invalid',String(!!message));
  submit.disabled=busy||!input.value.trim()||!!siteInputError(input.value);
 };
 const pending=value=>{
  busy=cancel.disabled=input.disabled=list.inert=value;
  submit.disabled=value||!input.value.trim()||!!siteInputError(input.value);
 };
 cancel.onclick=()=>{if(!busy)panel.remove()};
 panel.onkeydown=e=>{if(e.key==='Escape'){e.preventDefault();cancel.click()}};
 input.oninput=()=>validate();
 form.onsubmit=async e=>{
  e.preventDefault();
  if(busy||submit.disabled)return;
  const before=new Set(keyList()),value=input.value.trim();
  pending(true);
  try{
   const result=await nativeCall('addSite',{value});
   panel.remove();
   await afterAddition(before,result);
  }catch(e){
   if(!panel.isConnected)return toast(e.message,'error');
   pending(false);validate(e.message);input.focus();
  }
 };
 for(const key of Object.keys(categories)){
  const choice=categoryChoice(list,key,async()=>{
   if(busy)return;
   pending(true);
   try{await addCategory(panel,key)}
   finally{if(panel.isConnected){pending(false);choice.focus()}}
  });
 }
 settingsPart(list,'','Сайты целиком','h3');
 for(const [kind,name,description] of sitePresets){
  list.append(presetButton(kind,name,description,()=>{
   if(!busy)choosePreset(kind,name,()=>addSite(input.value,kind));
  }));
 }
 validate();
 (returnCategory?list.querySelector('[data-kind="'+returnCategory+'"]'):input).focus();
}
async function addCategory(panel,key){
 const {id,action}=categories[key];
 const origin=document.getElementById('home').classList.contains('on')?'home':'list';
 try{
  const result=state.rules[id]?null:await nativeCall(action);
  panel?.remove();
  document.getElementById('searchInput').value='';
  if(result?.draft)return beginAddition(result.draft,origin);
  if(result)await refresh();
  if(state.rules[id])edit(key,origin);
  if(result?.notice)toast(result.notice);
 }catch(e){toast(e.message,'error')}
}
let addMenuCleanup=null;
function closeAddMenu(returnFocus=true){if(addMenuCleanup)addMenuCleanup(returnFocus)}
function addMenu(trigger){
 const kind=trigger?'choice':addKind(currentFilter);
 if(kind==='site'){document.getElementById('addButton').focus();return addSite()}
 if(kind==='app')return addApp();
 if(addMenuCleanup){closeAddMenu();return}
 const owner=trigger||document.getElementById('addButton'),menu=document.createElement('div');menu.className='add-type-menu';menu.setAttribute('role','menu');menu.setAttribute('aria-label','Что добавить');owner.setAttribute('aria-expanded','true');
 const choices=[],options=[['window','Приложение',addApp],['globe','Сайт',addSite]];
 for(const [kind,label,action] of options){
  const row=button('','add-type-choice',()=>{closeAddMenu();action()});
  row.setAttribute('role','menuitem');
  row.append(drawIcon(kind),label);
  menu.append(row);choices.push(row);
 }
 const outside=e=>{if(!menu.contains(e.target)&&!owner.contains(e.target))closeAddMenu(false)};
 addMenuCleanup=returnFocus=>{menu.remove();document.removeEventListener('pointerdown',outside,true);owner.setAttribute('aria-expanded','false');addMenuCleanup=null;if(returnFocus)owner.focus()};
 menu.onkeydown=e=>{if(e.key==='Escape'){e.preventDefault();closeAddMenu()}else if(e.key==='Tab'){closeAddMenu()}else if(['ArrowDown','ArrowUp'].includes(e.key)){e.preventDefault();let i=choices.indexOf(document.activeElement);choices[(i+(e.key==='ArrowDown'?1:choices.length-1))%choices.length].focus()}};
 owner.parentElement.append(menu);document.addEventListener('pointerdown',outside,true);choices[0].focus();
}

const cinemaTitle='Фильмы и сериалы',cinemaDescription='Сайты целиком, включая поддомены';
const presets=[
 ['games','Все игры','Steam и установленные игры'],
 ['video','Видео и стримы','YouTube, TikTok, Twitch'],
 ['cinema',cinemaTitle,cinemaDescription],
 ['shorts','Видеоплатформы','TikTok, YouTube, Instagram целиком'],
 ['social','Социальные сети','Instagram, Reddit, X, VK'],
 ['gaming','Игровые сайты','Poki, CrazyGames, Roblox, itch.io'],
 ['streams','Стримы','Twitch, Kick, Trovo, GoodGame'],
 ['news','Новости и обсуждения','Reddit, X, Дзен, Пикабу'],
 ['shopping','Покупки','Ozon, Wildberries, Avito, AliExpress'],
 ['all','Все сайты','Любой сайт, включая поддомены']
];
const sitePresets=[
 ['cinema','Онлайн-кинотеатры','Выбрать сайты из списка'],
 ...presets.filter(([kind])=>!['games','cinema','shorts'].includes(kind))
];
const presetPaths={
 games:'M7 7h10c2 0 3 3 4 9 .4 3-2 4-4 1l-2-3H9l-2 3c-2 3-4.4 2-4-1 1-6 2-9 4-9ZM6 11h4M8 9v4M16 10h.01M18 12h.01',
 video:'M9 7v10l8-5Z M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Z',
 cinema:'M3 9h18v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2ZM3 9l-1-4 18-3 1 4ZM7 4.2l3 3.6M13 3.2l3 3.6M10 12l5 3-5 3Z',
 shorts:'M8 2h8a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2ZM10 8l5 4-5 4Z',
 social:'M21 11a8 8 0 0 1-8 8H6l-4 3V11a9 9 0 0 1 18 0ZM7 10h.01M11 10h.01M15 10h.01',
 news:'M5 3h16v15a3 3 0 0 1-3 3H6a3 3 0 0 1-3-3V7h2M5 3v15a3 3 0 0 0 3 3M9 7h8M9 11h8M9 15h5',
 shopping:'M4 7h16l1 14H3ZM8 8V6a4 4 0 0 1 8 0v2',
 all:'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM3 12h18M12 3c5 5 5 13 0 18-5-5-5-13 0-18Z'
};
iconPaths.movies=presetPaths.cinema;
iconPaths.shorts=presetPaths.shorts;
presetPaths.gaming=presetPaths.games;
presetPaths.streams='M14 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0ZM8 7a6.5 6.5 0 0 0 0 10M16 7a6.5 6.5 0 0 1 0 10M5 4a10.5 10.5 0 0 0 0 16M19 4a10.5 10.5 0 0 1 0 16';
iconPaths.globe=presetPaths.all;
function presetButton(id,name,description,action,symbol='arrow'){
 const row=button('','preset-row',action);row.dataset.kind=id;
 const mark=document.createElement('span');mark.className='preset-mark';
 const svg=drawIcon(id);if(presetPaths[id])svg.querySelector('path').setAttribute('d',presetPaths[id]);mark.append(svg);
 const copy=document.createElement('span');copy.className='preset-copy';
 const title=document.createElement('strong');title.textContent=name;
 const caption=document.createElement('span');caption.textContent=description;copy.append(title,caption);
 const icon=drawIcon(symbol);icon.classList.add('preset-chevron');
 row.append(mark,copy,icon);
 return row;
}
function categoryChoice(panel,key,add){
 const {id,name,description}=categories[key],existing=state.rules[id];
 const row=presetButton(id,name,existing?'В списке · Открыть правило':description,add,existing?'arrow':'plus');
 row.classList.add('category-choice');
 if(existing)row.classList.add('existing');
 panel.append(row);
 return row;
}
function renderPresets(){
 const list=document.querySelector('#presets .items');list.replaceChildren();
 for(const [id,name,description] of presets){
  list.append(presetButton(id,name,description,()=>choosePreset(id,name)));
 }
}
async function choosePreset(kind,title,onBack=null){
 const home=document.getElementById('home').classList.contains('on');
 const p=overlay(title),loading=document.createElement('p');
 p.classList.add('preset-panel');p.dataset.kind=kind;
 let adding=false;
 const leave=()=>{if(!adding){p.remove();onBack?.()}};
 p.addEventListener('keydown',e=>{if(e.key==='Escape'){e.preventDefault();leave()}});
 loading.textContent='Ищу…';p.append(loading);
 let result;
 try{result=await nativeCall('catalog',{kind})}
 catch(e){loading.textContent=e.message;p.append(button('Назад','secondary',leave));return}
 if(!p.isConnected)return;
 loading.remove();
 const list=document.createElement('div');list.className='items';
 const choices=(result.items||[]).filter(item=>kind==='games'||!siteCovered(item.id,state.rules.domains));
 const matching=onBack?[]:kind==='cinema'?['category:series','category:movies']:kind==='shorts'?['category:shorts']:[];
 const alternatives=matching.map(key=>categoryChoice(p,key,async()=>{
  if(adding)return;
  pending(true);
  try{await addCategory(p,key)}
  finally{pending(false)}
 }));
 if((kind==='cinema'||alternatives.length)&&choices.length){
  const note=document.createElement('p');note.className='connection-intro';
  note.textContent=cinemaDescription;
  p.append(note);
 }
 for(const item of choices){
  const row=document.createElement('label');row.className='choice';
  const check=document.createElement('input');check.type='checkbox';check.checked=true;check.value=item.id;
  const text=document.createElement('span');text.textContent=item.name;row.append(check,text);list.append(row);
 }
 const actions=document.createElement('div');actions.className='buttons';
 const back=button('Назад','secondary',leave);actions.append(back);
 p.append(list,actions);
 if(!choices.length&&kind!=='games'){
  list.append(emptyState('Все сайты уже в списке','Действующие правила охватывают весь набор.','✓'));
 }
 if(!choices.length&&kind==='games')list.append(emptyState('Игр пока не нашлось','Добавь игру вручную или проверь, что она установлена.','◇'));
 const add=button('Добавить','primary',async()=>{
  const ids=[...list.querySelectorAll('input:checked')].map(c=>c.value);
  if(adding||!ids.length)return;
  pending(true);
  const before=new Set(keyList());
  try{
   const saved=await nativeCall('addPreset',{kind,ids,always:false});
   p.remove();
   if(home||onBack||saved?.draft)return await afterAddition(before,saved);
   document.getElementById('searchInput').value='';
   await refresh();currentFilter='all';
   document.querySelectorAll('[data-filter]').forEach(b=>b.classList.toggle('selected',b.dataset.filter==='all'));
   listSignature='';show('list');
   if(saved?.notice)toast(saved.notice);
  }catch(e){toast(e.message,'error')}
  finally{pending(false)}
 });
 const updateSelection=()=>{
  const count=list.querySelectorAll('input:checked').length;
  add.disabled=adding||count===0;add.textContent=count?(state.locked?'Далее · ':'Добавить · ')+count:'Выбери элементы';
 };
 function pending(value){
  adding=back.disabled=list.inert=value;
  for(const row of alternatives)row.disabled=value;
  updateSelection();
 }
 list.addEventListener('change',updateSelection);updateSelection();
 if(choices.length||kind==='games')actions.append(add);
}
function settingsRow(group,kind,title,detail='',value='',handler=null){
 const row=handler?button('','connection-row',handler):document.createElement('div');
 if(!handler)row.className='connection-row read-only';
 const copy=document.createElement('span'),label=document.createElement('strong');
 copy.className='connection-copy';label.textContent=title;copy.append(label);
 if(detail!==null){
  const small=document.createElement('small');small.textContent=detail;copy.append(small);
 }
 row.append(drawIcon(kind),copy);
 if(value!==null){
  const status=document.createElement('span');
  status.className='connection-state';status.textContent=value;row.append(status);
 }
 if(handler)row.append(drawIcon('arrow'));
 group.append(row);return row;
}
function panelHeader(p,title,back){p.querySelector('h3').remove();const header=document.createElement('div');header.className='head';const h=document.createElement('h2');h.textContent=title;header.append(h,button(back?'Назад':'Готово','header-link',()=>{p.remove();if(back)back()}));p.prepend(header)}
function preferences(title,kind,back){
 const panel=overlay(title);
 panel.classList.add('settings-page','preferences',kind);
 panelHeader(panel,title,back);
 const shade=document.createElement('div');shade.className='preferences-shade';panel.before(shade);
 const remove=panel.remove.bind(panel);
 // WebView2 can drop focus to the body when a status update hides a button.
 const escape=event=>{
  if(event.key==='Escape'&&!event.defaultPrevented){event.preventDefault();panel.remove()}
 };
 document.addEventListener('keydown',escape);
 panel.remove=()=>{document.removeEventListener('keydown',escape);dismissToast();shade.remove();remove()};
 shade.onclick=()=>panel.remove();
 return panel;
}
function settingsPart(parent,css,text='',tag='p'){
 const item=document.createElement(tag);item.className=css;item.textContent=text;parent.append(item);return item;
}
function settingsMessage(node,message,summary){
 // Keep a user's open disclosure across the periodic state refresh.
 message=String(message||'');
 if(node.message===message)return;
 node.message=message;
 if(message.length<=88&&message.split('\n').length<=2){setText(node,message);return}
 node.replaceChildren();
 const info=settingsPart(node,'more-info','','details');
 settingsPart(info,'',summary,'summary');
 settingsPart(info,'',message,'div');
}
function settingsAction(panel,control,run){
 control.onclick=async()=>{
  if(control.disabled)return;
  if(document.activeElement===control)panel.focus({preventScroll:true});
  control.disabled=true;control.dataset.busy='true';
  try{await run()}catch(error){if(panel.isConnected)toast(error.message,'error')}
  finally{
   delete control.dataset.busy;control.disabled=false;
   if(panel.isConnected)panel.sync?.();
  }
 };
 return control;
}
function updateConnectionStatus(){document.querySelector('.overlay.preferences')?.sync?.()}
function showSettings(){
 const mac=state.platform==='mac';
 const p=preferences('Настройки','settings-home');
 const group=settingsPart(p,'connection-group','','div');
 const sites=settingsRow(group,'browser','Блокировка сайтов',null,'',()=>showBrowserSettings(showSettings));
 sites.dataset.connection='summary';
 const counters=settingsRow(group,'clock','Счётчики браузеров',null,'',()=>showCounters(showSettings));
 counters.dataset.connection='counters';
 const guard=mac?settingsRow(group,'lock','Защита от VPN',null,'',()=>guardSettings()):null;
 if(guard)guard.dataset.connection='guard';
 const service=settingsPart(p,'service-status','','div');
 const health=settingsPart(service,'service-line','','span');
 health.dataset.connection='service';health.setAttribute('role','status');
 const info=settingsPart(service,'service-details','','details');
 settingsPart(info,'','Предупреждения','summary');
 settingsPart(info,'settings-note','Напомним за 30, 15, 5 и 1 минуту до блокировки. Всю последнюю минуту будет виден таймер.');
 const issue=settingsPart(p,'settings-note service-error','','div');
 const restart=button('Перезапустить службу','secondary wide');
 restart.dataset.connection='apps';p.append(restart);
 settingsAction(p,restart,async()=>{
  await nativeCall('restartService');await refresh();
  if(p.isConnected&&!state.backgroundReady)toast('Запускаю службу…');
 });
 p.sync=()=>{
  setText(sites.querySelector('.connection-state'),siteSummary());
  const u=state.usage||{},access=mac?u.tabAccess||{}:{};
  const linked=mac?u.browsers?.length:u.browsers?.some(id=>id==='chrome'||id==='edge');
  const denied=mac&&Object.entries(access).some(([id,status])=>['denied','unavailable'].includes(status)&&!u.browsers?.includes(id));
  const status=state.backgroundStarting?'Запуск…':!counterReady()?'Нет связи':denied?'Нет доступа':linked||Object.values(access).some(v=>['ok','allowed'].includes(v))?'Есть связь':mac?'':'Нет связи';
  setText(counters.querySelector('.connection-state'),status);
  if(guard)setText(guard.querySelector('.connection-state'),state.rules.vpnGuard?'Вкл.':'Выкл.');
  const error=state.backgroundMessage!=='Работает в фоне'?state.backgroundMessage:'';
  const proxyDown=state.proxyReady===false&&!!(state.systemSites?.connected||state.rules.domains.length);
  const problem=state.backgroundStarting?'':error||(!state.backgroundReady?'Фоновая служба недоступна':proxyDown?'Нет связи с фильтром сайтов':'');
  setText(health,state.backgroundStarting?'Запуск службы…':!state.backgroundReady?'Нет связи со службой':problem?'Проверь службу':'Служба работает');
  health.classList.toggle('has-error',!!problem);
  issue.hidden=!problem||problem==='Фоновая служба недоступна';
  settingsMessage(issue,problem,'Ошибка службы');
  restart.hidden=!!state.backgroundStarting||(state.backgroundReady&&!(mac&&proxyDown));
 };
 p.sync();
}
function guardDetail(){
 if(!state.rules.vpnGuard)return '';
 if(!state.backgroundReady)return 'Нет связи со службой';
 const labels={ok:'защищён',checking:'проверка',waiting:'нужно разрешение',denied:'нет доступа',unsupported:'скрыт',failed:'ошибка проверки',unprotected:'не защищён'};
 return Object.entries(state.systemSites?.browserStatus||{}).map(([name,value])=>name+' — '+(labels[value]||value)).join('\n');
}
function guardSettings(back=showSettings){
 if(state.platform!=='mac')return;
 const p=preferences('Защита от VPN','guard-page',back);
 const group=settingsPart(p,'connection-group','','div');
 const row=settingsRow(group,'lock','Проверять вкладки',null,null);
 const toggle=button('','switch');
 toggle.setAttribute('role','switch');toggle.setAttribute('aria-label','Защита от VPN');row.append(toggle);
 settingsAction(p,toggle,async()=>{
  if(!state.rules.vpnGuard){
   confirmation.hidden=false;
   cancel.focus();
   return;
  }
  if(state.locked)return;
  await nativeCall('vpnGuard',{enabled:false});await refresh();
 });
 const locked=settingsPart(p,'settings-note locked-note','Отключить защиту можно после снятия замка.');
 settingsPart(p,'settings-note',guardExplanation);
 const confirmation=settingsPart(p,'buttons guard-confirm','','div');
 confirmation.hidden=true;
 const cancel=button('Отмена','secondary',()=>{confirmation.hidden=true;p.sync();toggle.focus()});
 const enable=button('Включить','primary');
 confirmation.append(cancel,enable);
 settingsAction(p,enable,async()=>{
  cancel.disabled=true;
  try{
   await nativeCall('vpnGuard',{enabled:true});
   await refresh();
   if(p.isConnected)(toggle.disabled?privacy:toggle).focus();
  }finally{cancel.disabled=false}
 });
 const detail=settingsPart(p,'settings-note guard-detail','','div');detail.dataset.connection='guard-detail';
 const privacy=button('Разрешения macOS','secondary wide');p.append(privacy);
 settingsAction(p,privacy,()=>nativeCall('automationSettings'));
 p.sync=()=>{
  const active=!!state.rules.vpnGuard;
  if(active)confirmation.hidden=true;
  setSwitch(toggle,active);
  toggle.disabled=!!(state.locked&&active||toggle.dataset.busy||!confirmation.hidden);
  locked.hidden=!state.locked||!active&&confirmation.hidden;
  const message=guardDetail();
  settingsMessage(detail,message,'Статус браузеров');detail.hidden=!message;
 };
 p.sync();
}
function browserName(id){return({chrome:'Chrome',edge:'Edge',firefox:'Firefox',safari:'Safari',yandex:'Яндекс Браузер',brave:'Brave',chromium:'Chromium',vivaldi:'Vivaldi',opera:'Opera'})[id]||id}
function categoryBrowserDetail(id,key){
 const u=state.usage||{},mac=state.platform==='mac';
 if(!state.backgroundReady||!usageIsLive(u))return 'Нет связи с фоновой службой';
 if(categoryBrowsers(key).includes(id))return 'Расширение подключено';
 if(!mac)return u.browsers?.includes(id)?'Обнови расширение':'Нет связи с расширением';
 const check=Object.entries(state.systemSites?.browserStatus||{}).find(([name])=>browserIdentifier(name)===id)?.[1];
 const access=check||u.tabAccess?.[id];
 if(access==='ok'||access==='allowed')return 'Есть доступ к вкладкам';
 if(access==='denied')return 'Нет доступа к вкладкам';
 if(access==='checking')return 'Проверяю доступ…';
 if(access)return 'Не удалось проверить вкладки';
 return u.browsers?.includes(id)?'Обнови расширение':'Доступ ещё не проверен';
}
function updateCounters(group,category=null){
 const u=state.usage||{},mac=state.platform==='mac';
 const ids=mac?['safari','chrome','yandex','edge']:['chrome','edge'];
 const running=category?Object.keys(state.systemSites?.browserStatus||{}).map(browserIdentifier):[];
 if(mac)for(const id of ['brave','chromium','vivaldi','opera'])if(u.tabAccess?.[id]||running.includes(id))ids.push(id);
 if(group.dataset.browsers!==ids.join(',')){
  group.dataset.browsers=ids.join(',');group.replaceChildren();
  for(const id of ids)settingsRow(group,id,browserName(id),'',null).dataset.counter=id;
 }
 for(const row of group.children){
  const id=row.dataset.counter,access=mac?u.tabAccess?.[id]:null,extension=u.browsers?.includes(id);
  let detail;
  if(category)detail=categoryBrowserDetail(id,category);
  else if(!counterReady())detail='Нет связи со счётчиком';
  else if(extension)detail=u.audioBrowsers?.includes(id)?'Активная вкладка и звук в фоне':'Активная вкладка · Звук не подтверждён';
  else if(id==='safari'){
   const tab={ok:'Вкладка: доступна',allowed:'Доступ разрешён',denied:'Вкладка: нет доступа',unavailable:'Вкладка недоступна'};
   detail=(tab[access]||'Вкладка не проверена')+' · Звук: недоступен';
  }
  else if(access==='ok'||access==='allowed')detail='Только активная вкладка';
  else if(access==='denied'||access==='unavailable')detail='Нет доступа к вкладке';
  else detail=mac?'Не проверен':'Нет связи с расширением';
  setText(row.querySelector('small'),detail);
 }
}
function showCounters(back,category=null){
 const mac=state.platform==='mac',p=preferences(category?categories[category].check:'Счётчики браузеров','counter-page',back||(()=>{}));
 const intro=settingsPart(p,'connection-intro',mac?'Для звука в фоне нужно расширение.':'Для таймера сайтов нужно расширение.');
 const group=settingsPart(p,'connection-group','','div');
 const safariNeedsAccess=()=>!category&&(!state.usage?.tabAccess?.safari||state.usage.tabAccess.safari==='unavailable');
 let privacy;
 if(mac){
  privacy=button('','primary wide');p.append(privacy);
  settingsAction(p,privacy,()=>nativeCall(safariNeedsAccess()?'requestSafariAccess':'automationSettings'));
 }
 const setup=button('',mac?'header-link':'primary wide');
 p.append(setup);
 settingsAction(p,setup,async()=>{
  await nativeCall('browserSetup');
  if(p.isConnected)showBrowserInstall(back,category);
 });
 p.sync=()=>{
  updateCounters(group,category);
  if(privacy)setText(privacy,safariNeedsAccess()?'Запросить доступ к Safari':'Разрешения macOS');
  const supported=mac?['chrome','yandex','edge']:['chrome','edge'];
  const connected=category?categoryBrowsers(category):state.usage?.browsers;
  const missing=supported.filter(id=>!connected?.includes(id));
  if(category){
   if(category==='category:shorts')setText(intro,mac?'Проверяем адреса коротких видео в открытых вкладках.':'Подключи расширение в каждом браузере для проверки адресов коротких видео.');
   else setText(intro,mac?'Проверяем адрес и заголовок. В Safari и с расширением учитываем и разметку страницы.':'Подключи расширение в каждом браузере. Оно проверит адрес, заголовок, описание и плеер.');
  }else intro.hidden=missing.length<supported.length||!counterReady();
  const label=missing.length===supported.length?'Подключить расширение':
   !missing.length?'Настроить расширение':missing.length===1?'Подключить '+browserName(missing[0]):'Подключить другой браузер';
  setText(setup,label);
 };
 p.sync();
}
// Use the same evidence for the home warning, settings summary and available action.
function siteFilter(){
 const s=state.systemSites||{},n=state.platform==='windows'?null:s.network;
 const retry={action:'connectSites',label:'Повторить подключение'};
 const offline={status:'Нет связи',problem:'Нет связи с блокировкой сайтов'};
 if(state.backgroundStarting||n?.starting)return {status:'Запуск…',problem:'Подключение фильтра…'};
 if(n?.requiresApproval)return {status:'Нужен доступ',problem:'Разреши сетевую службу в macOS',note:'Разреши фоновую работу Time Back.',action:'approveNetwork',label:'Открыть настройки macOS'};
 if(!state.backgroundReady||!state.proxyReady)return {...offline,action:'restartService',label:'Перезапустить службу'};
 if(s.conflict&&!s.connected)return {status:'Другой прокси',problem:'Другой прокси мешает фильтру',note:'Time Back не заменяет настройки других приложений.'};
 if(n?.error||s.message)return {status:'Ошибка',problem:'Ошибка сетевого фильтра',note:n?.error||s.message,...retry};
 if(n?.requested&&(n.running===false||n.proxyReady===false||n.enabled===false))return {...offline,...retry};
 // A tunnel alone says nothing about a filter that hasn't been requested yet.
 if(siteRulesActive()&&s.tunnelOverride&&n?.requested&&n.running&&n.enabled&&n.proxyReady)
  return {status:'Недоступен',problem:'VPN обходит сетевой фильтр',note:'VPN направляет трафик в обход фильтра.'};
 if(s.connected)return {status:'Подключён',ready:true,toggle:!!s.canDisconnect};
 if(s.partial)return {status:'Частично',problem:'Фильтр подключён не везде',...retry};
 if(n?.requested)return {...offline,...retry};
 return {status:'Отключён',problem:'Блокировка сайтов не подключена',toggle:true};
}
function siteSummary(){
 if(!state.rules.enabled)return 'Выкл.';
 if(!state.rules.domains.length)return categoryKeys().length?'Категории':'Нет сайтов';
 if(!siteRulesActive())return 'На паузе';
 const filter=siteFilter(),tabs=siteTabs();
 if(tabs.problem)return tabs.status;
 if(filter.ready)return 'Подключена';
 if(tabs.checked)return 'Только вкладки';
 return filter.status==='Отключён'?'Не подключена':filter.status;
}
function showBrowserSettings(back){
 const origin=typeof back==='function'?back:()=>{};
 const p=preferences('Блокировка сайтов','sites-page',origin);
 const group=settingsPart(p,'connection-group','','div');
 const row=settingsRow(group,'browser','Сетевой фильтр',null);
 row.dataset.connection='system';
 const toggle=button('','switch');toggle.dataset.connection='toggle';
 toggle.setAttribute('role','switch');toggle.setAttribute('aria-label','Сетевой фильтр');row.append(toggle);
 const tabs=state.platform==='mac'?settingsRow(group,'lock','Проверка вкладок',null,'',()=>guardSettings(()=>showBrowserSettings(origin))):null;
 if(tabs)tabs.dataset.connection='tabs';
 const note=settingsPart(p,'settings-note','','div');note.dataset.connection='note';
 const connect=button('','primary wide');connect.dataset.connection='connect';p.append(connect);
 const actions=settingsPart(p,'site-actions','','div');
 const targets=button('Настроить сайты','site-edit',()=>{
  p.remove();document.getElementById('searchInput').value='';
  setFilter(document.querySelector('[data-filter=site]'));show('list');
 });
 const restore=button('Отключить фильтр','text-action network-restore');
 actions.append(targets,restore);
 const locked=settingsPart(p,'settings-note locked-note','Отключить можно после снятия замка.');
 async function disconnect(){
  if(state.locked||!state.systemSites?.canDisconnect)return;
  p.sync();
  const result=await nativeCall('disconnectSites');await refresh();
  if(p.isConnected)toast(result.remaining>0?'Другие приложения изменили часть настроек':'Прежние настройки восстановлены',result.remaining>0?'info':'success');
 }
 settingsAction(p,restore,disconnect);
 settingsAction(p,toggle,async()=>{
  const filter=siteFilter();
  if(!filter.toggle)return;
  if(filter.ready)return disconnect();
  p.sync();
  await nativeCall('connectSites');await refresh();
 });
 settingsAction(p,connect,async()=>{
  const {action}=siteFilter();
  if(!action)return;
  p.sync();
  if(action!=='approveNetwork')setText(connect,action==='restartService'?'Перезапускаю…':'Подключаю…');
  await nativeCall(action);await refresh();
 });
 function status(row,value){
  const label=row.querySelector('.connection-state');
  label.hidden=!!value.toggle;
  setText(label,value.status);
  label.dataset.state=value.problem&&siteRulesActive()&&value.status!=='Запуск…'?'warning':'';
 }
 p.sync=()=>{
  const filter=siteFilter(),busy=!!(connect.dataset.busy||restore.dataset.busy||toggle.dataset.busy);
  status(row,filter);
  toggle.hidden=!filter.toggle;
  toggle.disabled=busy||!!(state.locked&&filter.ready);
  setSwitch(toggle,!!filter.ready);
  toggle.title=state.locked&&filter.ready?'Правила закреплены':'';
  if(tabs)status(tabs,siteTabs());
  settingsMessage(note,filter.note,'Причина ошибки');note.hidden=!filter.note;
  connect.hidden=!filter.action&&!connect.dataset.busy;
  connect.disabled=busy;
  if(!connect.dataset.busy)setText(connect,filter.label||'');
  targets.classList.toggle('header-link',!connect.hidden);
  targets.classList.toggle('primary',connect.hidden);targets.classList.toggle('wide',connect.hidden);
  const canRestore=state.systemSites?.canDisconnect&&!filter.ready;
  restore.hidden=!canRestore||!!state.locked;
  restore.disabled=!!state.locked||busy;
  locked.hidden=!state.locked||!canRestore;
 };
 p.sync();
}
function showBrowserInstall(back,category=null){
 const mac=state.platform==='mac',p=preferences('Подключение','install-page',()=>showCounters(back,category));
 settingsPart(p,'connection-intro',mac?'Папка extension открыта в Finder.':'Папка extension открыта в Проводнике.');
 const steps=settingsPart(p,'install-steps','','ol');
 for(const step of [mac?'Открой расширения Chrome, Яндекса или Edge.':'Открой расширения Chrome или Edge.','Включи режим разработчика.','Нажми «Загрузить распакованное» и выбери папку extension.'])settingsPart(steps,'',step,'li');
 const check=button('Проверить подключение','primary wide');p.append(check);
 settingsAction(p,check,async()=>{
  await refresh();
  if(!p.isConnected)return;
  showCounters(back,category);
  const connected=category?categoryBrowsers(category):state.usage?.browsers;
  if(!connected?.some(id=>['chrome','edge',...(mac?['yandex']:[])].includes(id)))toast('Нет связи. Проверь расширение в браузере.');
 });
}
async function removeOneTarget(key){
 const label=names(key),nextKey=[...rowNodes.keys()].find(k=>k!==key);
 const p=overlay('Убрать из списка?');p.classList.add('input-sheet','confirm-sheet','remove-sheet');
 const shade=document.createElement('div');shade.className='dialog-shade';p.before(shade);
 const originalRemove=p.remove.bind(p);p.remove=()=>{shade.remove();originalRemove()};
 const target=document.createElement('strong');target.className='remove-target';target.textContent=label;
 const copy=document.createElement('p');
 copy.textContent=(state.locked?'Правило удалится через 24 часа. ':'')+
  (categories[key]?'Отдельные правила сайтов останутся.':state.locked?'До этого удаление можно отменить.':'Правило для '+(key.startsWith('app:')?'приложения':'сайта')+' удалится.');
 const error=document.createElement('p');error.className='field-error';error.setAttribute('role','alert');error.hidden=true;
 const actions=document.createElement('div');actions.className='buttons';let busy=false;
 const cancel=button('Оставить','secondary',()=>{if(!busy)p.remove()});
 const remove=button('Убрать','danger',async()=>{
  if(busy)return;busy=true;remove.disabled=true;cancel.disabled=true;error.hidden=true;
  try{
   await nativeCall('removeTarget',{key});
   p.remove();await refresh();renderList();
   (rowNodes.get(key)?.remove||rowNodes.get(nextKey)?.remove||document.getElementById('addButton')).focus();
   changeResult(key,'Убрано из списка: '+label);
  }
  catch(e){error.textContent=e.message;error.hidden=false;busy=false;remove.disabled=false;cancel.disabled=false;cancel.focus()}
 });
 p.addEventListener('keydown',e=>{if(e.key==='Escape'&&!busy){e.preventDefault();p.remove()}});shade.onclick=()=>{if(!busy)p.remove()};
 actions.append(cancel,remove);p.append(target,copy,error,actions);cancel.focus();
}

document.querySelector('#editor .foot button').onclick=resetCommon;
document.querySelector('#home .icon-button').onclick=showSettings;
document.querySelector('#editor .back').onclick=leaveEditor;
// Items change while a list is open, and a warning or toast can resize it.
if(typeof ResizeObserver==='function'&&typeof MutationObserver==='function'){
 for(const list of document.querySelectorAll('#todayList,#list>.items')){
  const updateEdge=()=>{
   const remaining=list.scrollHeight-list.clientHeight-list.scrollTop;
   list.toggleAttribute('data-scroll-more',remaining>1);
  };
  new ResizeObserver(updateEdge).observe(list);
  new MutationObserver(updateEdge).observe(list,{childList:true,subtree:true});
  list.addEventListener('scroll',updateEdge,{passive:true});
 }
}
window.addEventListener('pywebviewready',refresh);
if(window.pywebview?.api||window.webkit?.messageHandlers?.timeback)refresh();
setInterval(()=>{if(!loading)refresh()},1000);
setInterval(()=>window.refreshCalendar?.(),10000);

function targetMenu(key,anchor){
 const device=document.querySelector('.device'),rect=anchor.getBoundingClientRect(),bounds=device.getBoundingClientRect();
 const shade=document.createElement('div');shade.className='action-dismiss';const menu=document.createElement('div');menu.className='target-menu';menu.setAttribute('role','menu');
 const footer=document.querySelector('#list .bottom-actions').getBoundingClientRect();
 if(rect.bottom+60>footer.top)menu.style.bottom=bounds.bottom-rect.top+4+'px';
 else menu.style.top=rect.bottom-bounds.top+4+'px';
 const close=()=>{shade.remove();menu.remove();anchor.focus()};
 const queued=pendingFor(key)?.kind==='remove';
 const remove=button(queued?'Отменить удаление':'Убрать из списка','target-menu-remove',async()=>{
  close();
  if(!queued)return removeOneTarget(key);
  try{await nativeCall('cancelChange',{key});await refresh();toast('Удаление отменено','success')}
  catch(e){toast(e.message,'error')}
 });
 remove.setAttribute('role','menuitem');menu.append(remove);shade.onclick=close;menu.onkeydown=e=>{if(e.key==='Escape'||e.key==='Tab'){e.preventDefault();close()}};device.append(shade,menu);remove.focus();
}

function updateSiteLimitNotice(){
 const box=document.getElementById('siteLimitNotice');if(!box||!state)return;
 const site=current?.startsWith('domain:'),common=current==='common',category=categories[current];
 box.hidden=!category&&!((site||common)&&document.querySelectorAll('#editor .switch')[1].getAttribute('aria-checked')==='true');if(box.hidden)return;
 const connected=state.usage?.browsers||[];
 if(!box.firstChild)box.append(document.createElement('p'),button('Счётчики браузеров','header-link',event=>{
  event.currentTarget.focus({preventScroll:true});showCounters(null,categories[current]?current:null);
 }));
 setText(box.lastChild,category?category.check+' в браузерах':'Счётчики браузеров');
 if(category){
  const mac=state.platform==='mac';
  const note=mac?(category.id==='shorts'?'Проверяем адреса страниц.':'Проверяем адрес и признаки на странице.'):'Для проверки нужно расширение Chrome или Edge.';
  setText(box.firstChild,note+' Возможны ошибки распознавания.');
  return;
 }
 setText(box.firstChild,state.platform==='mac'?'Safari считает только активную вкладку. Звук в фоне доступен в Chrome, Edge и Яндексе с расширением.':connected.length?'Время считается в '+connected.map(browserName).join(', ')+'.':'Для дневного лимита сайта подключи расширение Chrome или Edge.');
}

function siteInputError(value){
 let input=value.trim();if(!input||input==='*')return '';const invalid='Укажи домен или ссылку, например youtube.com.';
 if(input.length>2048||/\s/.test(input))return invalid;if(input.startsWith('*.'))input=input.slice(2);
 try{const candidate=input.includes('://')?input:'https://'+input;const url=new URL(candidate);const authority=candidate.split('://')[1].split(/[/?#]/)[0];const host=url.hostname.replace(/\.$/,'');
 if(!['http:','https:'].includes(url.protocol)||url.username||url.password||authority.includes(':')||host.length>253||! /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(host))return invalid;
 return ''}catch{return invalid}
}
