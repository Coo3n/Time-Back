'use strict';

(() => {
  const fullDate = new Intl.DateTimeFormat('ru-RU', {day:'numeric', month:'long'});
  const monthName = new Intl.DateTimeFormat('ru-RU', {month:'long'});
  const range = new Intl.DateTimeFormat('ru-RU', {day:'numeric', month:'short'});
  const rate = new Intl.NumberFormat('ru-RU', {maximumFractionDigits:2});
  const pad = n => String(n).padStart(2,'0');
  const key = d => [d.getFullYear(),pad(d.getMonth()+1),pad(d.getDate())].join('-');
  // Local calendar arithmetic. Midnight may be skipped during a time-zone change.
  const day = (d,offset=0) => new Date(d.getFullYear(),d.getMonth(),d.getDate()+offset,12);
  const entry = data => data && {
    sites:data.sites||0, apps:data.apps||0, off:data.off||0, pauses:data.pauses||0,
    minutes:data.minutes||0, attempts:(data.sites||0)+(data.apps||0)
  };
  function level(record) {
    if(!record)return 'unknown';
    if(!record.attempts)return record.minutes>0?'zero':'off';
    return record.attempts<=2?'few':record.attempts<=5?'some':'many';
  }
  function duration(minutes) {
    if(!minutes)return '0 мин';
    if(minutes<1)return 'меньше минуты';
    const h=Math.floor(minutes/60),m=Math.floor(minutes%60);
    return [h&&h+' ч',m&&m+' мин'].filter(Boolean).join(' ');
  }
  function element(tag,css,text) {
    const n=document.createElement(tag);
    if(css)n.className=css;
    if(text!=null)n.textContent=text;
    return n;
  }
  function compare(container,days,today) {
    const start=day(today,-14);
    const records=Array.from({length:14},(_,i)=>entry(days[key(day(start,i))]));
    if(!records.every(r=>r?.minutes>0)){
      container.replaceChildren(element('span','cal-muted','Для сравнения нужны 14 дней подряд с включёнными ограничениями.'));
      return;
    }
    const weeks=[0,7].map(offset=>{
      const week=records.slice(offset,offset+7);
      const total=week.reduce((n,r)=>n+r.attempts,0);
      const minutes=week.reduce((n,r)=>n+r.minutes,0);
      return {total,minutes,perHour:total*60/minutes,
        label:range.formatRange(day(start,offset),day(start,offset+6))};
    });
    const maximum=Math.max(...weeks.map(w=>w.perHour));
    container.replaceChildren(element('strong','','Попытки за час ограничений'));
    for(const week of weeks){
      const row=element('div','cal-comparison');
      const value=week.perHour && week.perHour<.01?'< 0,01':rate.format(week.perHour);
      const track=element('span','cal-track');
      const fill=element('span');
      fill.style.width=(maximum?week.perHour/maximum*100:0)+'%';
      track.append(fill);
      row.title='Попытки открытия — '+week.total+' · Ограничения — '+duration(week.minutes);
      row.append(element('span','',week.label),track,element('b','',value));
      container.append(row);
    }
  }

  window.showCalendar = function showCalendar() {
    const panel=overlay('Мой прогресс');
    panel.classList.add('settings-page','calendar-page');
    panelHeader(panel,'Мой прогресс');
    let today=day(new Date()),selected=today,days={},problem='Загружаю историю…';
    const nav=element('div','cal-nav');
    const heading=element('strong');
    const earlier=button('','cal-previous',()=>moveMonth(-1));
    const later=button('','cal-next',()=>moveMonth(1));
    earlier.append(drawIcon('arrow'));later.append(drawIcon('arrow'));
    earlier.setAttribute('aria-label','Предыдущий месяц');
    later.setAttribute('aria-label','Следующий месяц');
    nav.append(heading,earlier,later);
    const weekdays=element('div','cal-week');
    for(const label of ['Пн','Вт','Ср','Чт','Пт','Сб','Вс'])weekdays.append(element('span','',label));
    const grid=element('div','cal-grid');
    grid.setAttribute('role','group');
    const legend=element('div','cal-legend');
    legend.append(element('strong','','Попытки'));
    for(const [tone,label] of [['zero','0'],['few','1–2'],['some','3–5'],['many','6+'],['off','Выкл.'],['unknown','Нет данных']]){
      const cell=element('span','',label);
      cell.dataset.level=tone;
      legend.append(cell);
    }
    const detail=element('div','cal-detail');
    detail.setAttribute('role','status');
    const trend=element('div','cal-trend');
    panel.append(nav,weekdays,grid,legend,detail,trend);

    function showDay(date) {
      selected=date;
      for(const b of grid.children){
        const chosen=b.dataset.date===key(date);
        b.setAttribute('aria-pressed',String(chosen));
        b.tabIndex=chosen?0:-1;
      }
      const record=entry(days[key(date)]);
      const top=element('div','cal-detail-head');
      top.append(element('strong','',fullDate.format(date)));
      detail.replaceChildren(top);
      if(!record){
        detail.append(element('span','cal-muted',problem||'За этот день нет данных.'));
        return;
      }
      top.append(element('span','cal-muted','Ограничения · '+duration(record.minutes)));
      const values=element('div','cal-values');
      for(const [label,count] of [['Сайты',record.sites],['Приложения',record.apps],['Выключения',record.off],['Экстренные паузы',record.pauses]]){
        const metric=element('span','',label);
        metric.append(element('b','',count));
        values.append(metric);
      }
      detail.append(values);
    }
    function render() {
      const first=day(selected,1-selected.getDate());
      const name=monthName.format(first);
      heading.textContent=name[0].toUpperCase()+name.slice(1)+' '+first.getFullYear();
      grid.setAttribute('aria-label','Попытки открытия за месяц · '+heading.textContent);
      const hadNextFocus=document.activeElement===later;
      later.disabled=key(first).slice(0,7)===key(today).slice(0,7);
      grid.replaceChildren();
      for(let d=first;d.getMonth()===first.getMonth();d=day(d,1)){
        const k=key(d),r=entry(days[k]);
        const cell=button(String(d.getDate()),'cal-day',()=>showDay(d));
        if(d.getDate()===1)cell.style.gridColumnStart=String((d.getDay()+6)%7+1);
        cell.dataset.date=k;
        cell.disabled=d>today;
        if(!cell.disabled)cell.dataset.level=level(r);
        if(k===key(today))cell.setAttribute('aria-current','date');
        cell.title=fullDate.format(d)+(cell.disabled?'':!r?' · Нет данных':
          ' · Попытки открытия — '+r.attempts+' · Ограничения — '+duration(r.minutes));
        cell.setAttribute('aria-label',cell.title);
        grid.append(cell);
      }
      grid.classList.toggle('cal-six',grid.childElementCount+(first.getDay()+6)%7>35);
      showDay(selected);
      if(hadNextFocus&&later.disabled)grid.querySelector('[aria-pressed=true]').focus();
      if(problem)trend.replaceChildren();
      else compare(trend,days,today);
    }
    function moveMonth(delta){
      const end=new Date(selected.getFullYear(),selected.getMonth()+delta+1,0,12);
      const target=day(end,Math.min(0,selected.getDate()-end.getDate()));
      selected=target>today?today:target;
      render();
    }
    grid.addEventListener('keydown',event=>{
      const offset={ArrowLeft:-1,ArrowRight:1,ArrowUp:-7,ArrowDown:7}[event.key];
      if(!offset)return;
      event.preventDefault();
      const next=day(selected,offset);
      if(next>today)return;
      if(next.getMonth()===selected.getMonth())showDay(next);
      else{selected=next;render()}
      grid.querySelector('[aria-pressed=true]').focus();
    });
    panel.receiveStats=(records,error)=>{
      const now=day(new Date());
      if(problem===error&&key(now)===key(today)&&JSON.stringify(records)===JSON.stringify(days))return;
      const focused=grid.contains(document.activeElement);
      if(key(selected)===key(today)||selected>now)selected=now;
      today=now;days=records;problem=error;
      render();
      if(focused)grid.querySelector('[aria-pressed=true]').focus();
    };
    render();
    return window.refreshCalendar();
  };

  window.refreshCalendar = async function refreshCalendar(){
    const panel=document.querySelector('.calendar-page');
    if(!panel||panel.loadingStats)return;
    panel.loadingStats=true;
    try{
      const data=await nativeCall('attemptStats');
      if(panel.isConnected)panel.receiveStats(data.days||{},'');
    }catch{
      if(panel.isConnected)panel.receiveStats({},'Не удалось загрузить историю.');
    }finally{panel.loadingStats=false}
  };
})();
