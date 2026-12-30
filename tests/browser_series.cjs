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
assert.equal(sample('Сериалы 2026','https://smotrim.ru/serials/2026',[]),true);
assert.equal(sample('Новости','https://smotrim.ru/news/123',[]),false);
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
assert.equal(sample('Север | Аниме','/opaque',[seasonPlayer]),true);
assert.equal(sample('Север | Аниме','/opaque',[embed]),false);
assert.equal(sample('Обзор аниме','/opaque',[seasonPlayer]),false);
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

// Season pages can use a lazy player and SEO titles distinct from document.title.
const anime='/catalog/item/sakura-2nd-season-2026-01-02';
assert.equal(sample('Сакура','https://old.yummyani.me'+anime,[]),true);
const animeTitle='Сакура 2 — смотреть аниме онлайн бесплатно на YummyAnime | Ями Аниме';
const animeMeta={description:'Смотреть аниме Сакура 2 онлайн бесплатно с субтитрами, все серии и сезоны подряд'};
assert.equal(sample(animeTitle,'https://old.yummyani.me'+anime,[],[],'video.tv_show',animeMeta),true);
assert.equal(sample(animeTitle,'/opaque/1',[],[],'video.tv_show',animeMeta),true);
assert.equal(sample('Смотреть аниме «Луна» онлайн','/film/1',[],[],'video.movie'),false);
assert.equal(sample('Смотреть аниме «Луна» онлайн','/film/1',[video],[],'video.movie'),false);
assert.equal(sample('Смотреть обзор сериала «Луна» онлайн','/video/1',[],[],'video.tv_show'),false);
assert.equal(sample('Смотреть сериал «Север» онлайн','/show/1',[],[series]),true);
assert.equal(sample('Север','/show/1',[],[series]),false);
assert.equal(sample('Смотреть аниме Сакура онлайн',anime,[]),true);
assert.equal(sample('Только аниме','/catalog/item/feature-film',[video]),false);
assert.equal(sample('Обзор аниме','https://old.yummyani.me'+anime,[video]),false);
assert.equal(sample('Смотреть аниме онлайн',anime,[video],[],'article'),false);
for (const key of ['og:title','twitter:title']) {
  assert.equal(sample('Плеер','/video/123',[video],[],'',{[key]:'Луна. 3-й сезон. Серия 7'}),true);
  assert.equal(sample('Плеер','/video/123',[video],[],'',{[key]:'Трейлер. Луна. Серия 7'}),false);
}
assert.equal(sample('Север','/video/1',[video],[{'@type':'VideoObject',name:'Север. Сезон 3. Серия 1'}]),true);
assert.equal(sample('Север','/video/1',[video],[{'@type':'Organization',name:'Север. Сезон 3. Серия 1'}]),false);
assert.equal(sample('Север','/video/1',[video],[],'',{'video:series':'https://mirror.test/series/north'}),true);
assert.equal(sample('Смотрим','https://smotrim.ru/',[video],[series]),false);
assert.equal(sample('СМОТРИМ ГЛАВНОЕ, ВЕСТИ, ФИЛЬМЫ, СЕРИАЛЫ, ШОУ И ЭФИР РОССИЙСКИХ КАНАЛОВ',
  'https://smotrim.ru/',[video],[{'@type':'Organization'},{'@type':'WebPage'}],'website'),false);
assert.equal(sample('Смотреть сериалы онлайн, бесплатные многосерийные фильмы в хорошем качестве',
  'https://smotrim.ru/serials',[]),true);
assert.equal(sample('Сериал Ночной город (2026) — смотреть онлайн в хорошем качестве на «СМОТРИМ»',
  'https://smotrim.ru/brand/123',[],[],'video.movie',{description:'Смотрите сериал Ночной город'}),true);
assert.equal(sample('Сериал Ночной город 1 сезон 1 серия - смотреть онлайн в хорошем качестве на «СМОТРИМ»',
  'https://smotrim.ru/video/456',[],[],'video.episode'),true);
assert.equal(sample('Фильм Тихий океан (2027) — смотреть онлайн бесплатно в хорошем качестве на «СМОТРИМ»',
  'https://smotrim.ru/brand/765',[video],[],'video.movie'),false);
assert.equal(sample('Смотреть сериал Север онлайн','https://smotrim.ru.invalid/brand/123',[],[],'video.movie'),false);
assert.equal(sample('Новости. Видео','https://smotrim.ru/video/123',[video],[series]),false);
assert.equal(sample('Смотрим','https://smotrim.ru/article/123',[video],[],'',{'og:title':'Сериал Север. Серия 2'}),false);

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
function classify(categories=['series', 'movies', 'shorts'], redirects) {
  let result;
  handler({type:'timeback-media',categories,redirects},{id:'fixture'},value=>{result=value});
  return result;
}
const film = {'@type':'Movie',name:'Океан'};
const movieDescription = {description:'Смотреть фильм Океан онлайн полностью в хорошем качестве'};
for (const example of [
  ['Океан', '/play/41', [{...video,duration:5400}], [film]],
  ['Океан', '/item/41', [embed], [], 'video.movie', movieDescription],
  ['Океан — фильм смотреть онлайн', 'https://smotrim.ru/brand/76503', [], [], 'video.movie'],
  ['Смотреть аниме «Луна» онлайн','/film/1',[video],[],'video.movie'],
  ['Новый фильм Океан — смотреть онлайн в HD', '/player/4', [embed]],
]) {
  sample(...example);
  assert.equal(classify(), 'movies', example[0]);
  assert.equal(classify(['series']), false);
  assert.equal(classify(['shorts']), false);
}
for (const example of [
  ['Трейлер фильма смотреть онлайн', '/film/4', [video], [film]],
  ['Отзывы', '/review/4', [video], [film]],
  ['Океан', '/play/41', [video], [film]],
  ['Океан', 'https://www.imdb.com/title/tt12345/', [{...video,duration:5400}], [film]],
  ['Океан', '/film/4', [{...embed,getAttribute:()=>'/embed/trailer/1'}], [film], '', movieDescription],
  ['Фильм Океан', '/item/4', [], [film]],
  ['Смотреть фильмы и сериалы онлайн бесплатно','/',[video]],
  ['Урок монтажа. Фильм смотреть онлайн','/courses/2',[video],[film]],
  ['Новости кино', '/watch/41',[video], [film]],
  ['Смотреть подборку фильмов','/movies/3',[video],[{'@type':'ItemList'}]],
  ['Вести', 'https://smotrim.ru/video/42',[video],[],'video.movie'],
  ['Смотреть обычный ролик','https://youtube.com/watch?v=abc',[video],[film]],
  ['Обзор фильма','/watch/41',[video],[film]],
  ['Смотреть аниме онлайн','/video/1',[embed],[],'video.movie']
]) {
  sample(...example);
  assert.equal(classify(), false, example[0]);
}
sample('Драма 2 сезон 1 серия смотреть онлайн','/film/12',[video],[],'video.movie');
assert.equal(classify(),'series');
assert.equal(classify(['movies']),false);
for (const address of ['youtube.com/shorts/123','m.youtube.com/shorts','instagram.com/reels/42',
  'www.instagram.com/user/reel/45','vk.com/clip-12_34','vk.ru/clips','vkvideo.ru/clips-11',
  'www.tiktok.com/','tiktok.com/@author/video/123','tiktok.com/foryou']) {
  sample('Видео', 'https://'+address, []);
  assert.equal(classify(), 'shorts', address);
  assert.equal(classify(['series','movies']), false);
}
redirect = null;
classify(['shorts'],{shorts:blocked});
assert.equal(redirect,blocked);
for (const address of ['youtube.com/watch?v=shorts','youtube.com/results?search_query=/shorts/1',
  'youtube.com.evil.test/shorts/1','instagram.com/direct/inbox','vk.com/video123','vk.ru/im',
  'tiktok.com/messages','tiktok.com/@author','tiktok.com/login','example.org/shorts/1']) {
  sample('Видео','https://'+address,[]);
  assert.equal(classify(),false,address);
}
console.log('PASS: series and SEO evidence, review/search/catalogue negatives, lazy SPA and safe redirect');
