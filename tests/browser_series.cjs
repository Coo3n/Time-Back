// Synthetic top-frame documents only. No browser profile or native host.
const assert = require('node:assert/strict'), vm = require('node:vm'), fs = require('node:fs');
const source = fs.readFileSync(require.resolve('../browser/extension/content.js'), 'utf8');
const blocked = 'chrome-extension://fixture/blocked.html#reason=limit&at=12345678';
const video = {
  tagName:'VIDEO', controls:true, pause(){},
  getBoundingClientRect:()=>({width:640,height:360})
};
const embed = {...video,tagName:'IFRAME',id:'',className:'',getAttribute:()=>'/embed/0'};
const metadata = types=>types.map(type=>({textContent:JSON.stringify(type)}));
let handler, redirect;
const bridge = {id:'fixture',getURL:path=>'chrome-extension://fixture/'+path,
  onMessage:{addListener:fn=>{handler=fn}}};
const window={};window.top=window;
const location=new URL('https://mirror.test/watch');
location.replace=value=>{redirect=value};
const document={
  title:'', visibilityState:'visible', players:[], data:[],
  querySelector:selector=>{
    for (const [key,value] of Object.entries(document.meta)) {
      if(selector.includes('"'+key+'"'))return {content:value};
    }
    if(selector.includes('[itemscope]') && document.schema)return {getAttribute:()=>document.schema};
    return selector.includes('og:type')?{content:document.type}:null;
  },
  querySelectorAll:selector=>selector.startsWith('script')?document.data:document.players
};
const context=vm.createContext({window,location,document,URL,chrome:{runtime:bridge},
  performance:{getEntriesByType:()=>[{type:'navigate'}]},
  getComputedStyle:()=>({visibility:'visible',opacity:'1'})});
vm.runInContext(source,context);
function inspect(destination=null) {
  let result;
  handler({type:'timeback-series',redirect:destination},{id:'fixture'},value=>{result=value});
  return result;
}
const sample=(title,path,players=[video],data=[],og='',meta={},schema='')=>{
  location.href=new URL(path,'https://mirror.test/').href;
  document.title=title; document.players=players; document.data=metadata(data); document.type=og;
  document.meta=meta;document.schema=schema;
  return inspect();
};
const series={'@context':'https://schema.org','@graph':[
  {'@type':'WebPage',mainEntity:{'@type':['CreativeWork','TVEpisode']}}]};
for (const example of [
  ['Ночной город 2 сезон 8 серия смотреть онлайн','/movie/1'],
  ['Ночной город','/serialy/nochnoy-gorod',[embed]],
  ['Mystery S02E03','/shows/1'],
  ['Ночной город','/play/1',[embed],[series]],
  ['Ночной город','/play/1',[video],[],'video.tv_show'],
  ['Игра престолов сериал смотреть онлайн','/1'],
  ['Волна 1 серия смотреть онлайн','/serials/volna',[]],
  ['Новая серия','/#/series/episode/15',[embed]],
  ['Ночной город все серии','/1']
]) assert.equal(sample(...example),true,example[0]);
for(const example of [
  ['Сериал','/'],
  ['Футбол. Сезон 2026','/sport/live'],
  ['Сериализация данных онлайн','/python/serialization'],
  ['Apple Watch Series 9','/shop/watch'],
  ['Видео','/watch?title=series-S01E02'],
  ['Где смотреть сериал онлайн','/serials/1'],
  ['Трейлер 2 сезон 1 серия','/serials/1',[video],[series]],
  ['Обзор сериала 1 сезон','/watch',[embed],[series]],
  ['Урок 7. Сериал 1 сезон 2 серия','/lessons/1'],
  ['Сериал 1 сезон 1 серия','/docs/examples'],
  ['Рейтинг сериалов','/catalog',[video],[{'@type':'ItemList',itemListElement:[series]}]],
  ['Тёмная волна 1 серия','/review/1',[video],[series]],
  ['Название S01E01','/blog/post',[video]],
  ['Название S01E01','/news/1',[video],[series]],
  ['Название S01E01','/1',[video],[series,{'@type':'NewsArticle'}]],
  ['Кино','/film/1',[video],[{'@type':'Movie'}]],
  ['Новость','/x',[video],[],'article'],
  ['Смотреть сериал S04E14','https://google.com/search?q=abc'],
  ['Смотреть сериал S04E14','https://vk.com/video'],
  ['Смотреть сериал S04E14','https://www.youtube.com/watch?v=abc'],
  ['Ночной город','/abc',[],[series]],
  ['Ночной город S04E01','/abc',[{...video,getBoundingClientRect:()=>({width:80,height:40})}]],
  ['Ночной город S04E01','/abc',[{...video,muted:true,loop:true,controls:false}]]
]) assert.equal(sample(...example),false,example[0]);

// Generic mirror titles and opaque URLs. Descriptors are independent signals,
// never a reason to block a player-free page or an editorial embed.
for (const key of ['description','og:description','twitter:description']) {
  const viewing={[key]:'Смотрите сериал «Север» в HD. Все серии 3-го сезона онлайн.'};
  assert.equal(sample('Север','/item/1845',[embed],[],'',viewing),true,key);
  assert.equal(sample('Север','/item/1845',[],[],'',viewing),false,key+' no player');
  for (const value of [
    'Этот сериал обсуждали вчера.',
    'Смотрите фильмы и сериалы онлайн бесплатно в нашем каталоге',
    'Смотрите онлайн новости спорта. Прямой эфир.',
    'Где можно посмотреть сериал «Север» онлайн — обзор платформ',
    'Рецензия на сериал «Север». Смотрите 1 серию онлайн.',
    'Подборка лучших сериалов. Смотреть все серии онлайн',
    'Онлайн курс о съёмках. Смотрите второй сезон сериалов.',
    'Смотрите сериалы онлайн бесплатно',
  ]) assert.equal(sample('На главную','/1',[video],[],'',{[key]:value}),false,value);
  assert.equal(sample('Север','/articles/1845',[embed],[],'',viewing),false);
  assert.equal(sample('Север','/1',[embed],[],'article',viewing),false);
  assert.equal(sample('Север','/1',[embed],[{'@type':'Article'}],'',viewing),false);
  assert.equal(sample('Север','/1',[embed],[{'@type':'ItemList'}],'',viewing),false);
  assert.equal(sample('Каталог','/catalog',[embed],[],'',viewing),false);
}
assert.equal(sample('Север','/1',[video],[],'',{},'https://schema.org/TVEpisode'),true);
assert.equal(sample('Север','/1',[video],[],'',{},'https://schema.org/NewsArticle'),false);
assert.equal(sample('Север','/1',[video],[{'@type':'VideoObject',description:'Streaming now: Season 2 Episode 4 in English'}]),true);
assert.equal(sample('Север','/1',[embed],[{'@type':'WebPage',mainEntity:{'@type':'VideoObject',description:'Смотреть 3-ю серию онлайн'}}]),true);
assert.equal(sample('Север','/1',[video],[{'@type':'Organization',description:'Смотреть сериал онлайн'}]),false);
const seasonPlayer = {...embed,getAttribute:()=>'/embed/season/7'};
assert.equal(sample('Север','/opaque',[seasonPlayer],[],'',{description:'Смотрите онлайн в HD'}),true);
assert.equal(sample('Север','/opaque',[embed],[],'',{description:'Смотрите онлайн в HD'}),false);
assert.equal(sample('Обзор','/opaque',[seasonPlayer],[],'',{description:'Смотрите онлайн в HD'}),false);
assert.equal(sample('Сериалы онлайн бесплатно','/',[embed]),false);
assert.equal(sample('Север','/1',[embed]),false);
document.meta['og:description']='Смотреть 1 сезон сериала онлайн';
assert.equal(inspect(),true);
document.meta['og:description']='Смотреть матч онлайн';
assert.equal(inspect(),false,'stale SEO on same URL');
delete document.meta['og:description'];
document.data=metadata([{'@type':'VideoObject',description:'Watch S01E08 online'}]);
assert.equal(inspect(),true);
document.data=[];
assert.equal(inspect(),false,'removed JSON-LD');

// Same document, new URL/title/player. Reinspection must not retain old signals.
assert.equal(sample('Каталог','/'),false);
location.hash='#/series/season/1/episode/2';
document.title='Ночной город S01E02';
document.players=[embed];
document.data=[{textContent:'{broken'}];
assert.equal(inspect(),true);
assert.equal(redirect,undefined);
assert.equal(inspect(blocked+'&navigation=1'),true);
assert.equal(redirect,blocked+'&navigation=1');
document.visibilityState='hidden';
assert.equal(inspect(blocked+'&navigation=1'),true);
assert.equal(redirect,blocked);
redirect=undefined;
assert.equal(inspect('https://other.test/blocked.html'),true);
assert.equal(redirect,undefined);
assert.equal(sample('Каталог','/'),false);
console.log('PASS: series and SEO evidence, review/search/catalogue negatives, lazy SPA and safe redirect');
