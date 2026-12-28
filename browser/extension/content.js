'use strict';

const bridge = (globalThis.chrome || globalThis.browser).runtime;

// No observers on unrelated pages. Only the extension's top-frame request can
// trigger a local inspection, and the reply is a single boolean.
function words(value) {
  return ' ' + value.toLowerCase().replace(/[^\p{L}0-9]+/gu, ' ').trim() + ' ';
}

function pageMetadata() {
  const types = new Set();
  const descriptions = [], titles = [];
  const meta = key=>document.querySelector('meta[name="'+key+'" i], meta[property="'+key+'" i]')?.content;
  function heading(value) {
    if (typeof value === 'string' && titles.length < 8) titles.push(words(value.slice(0, 500)));
  }
  for (const key of ['og:title','twitter:title']) heading(meta(key));
  function describe(value) {
    if (typeof value === 'string' && descriptions.length < 10) descriptions.push(words(value.slice(0, 900)));
  }
  // Read only recognised descriptors. A SPA may replace these without a
  // navigation, so each inspection uses the current document, without a cache.
  for (const key of ['description','og:description','twitter:description']) {
    describe(meta(key));
  }
  describe(document.querySelector('meta[itemprop~="description" i]')?.content);
  const microdata = document.querySelector('[itemscope][itemtype*="schema.org/" i]');
  for (const type of microdata?.getAttribute('itemtype')?.split(/\s+/) || []) {
    types.add(type.split('/').pop().toLowerCase());
  }
  function visit(item, depth = 0) {
    if (!item || depth > 4 || typeof item !== 'object') return;
    if (Array.isArray(item)) {
      for (const child of item.slice(0, 40)) visit(child, depth + 1);
      return;
    }
    const nodeTypes = [item['@type']].flat().filter(t=>typeof t === 'string').map(t=>t.split('/').pop().toLowerCase());
    for (const type of nodeTypes) types.add(type);
    if (nodeTypes.some(type=>['webpage','videoobject','tvseries','tvseason','tvepisode','episode'].includes(type))) {
      heading(item.name);
      describe(item.description);
    }
    // Recommendations and review subjects are not the current episode.
    for (const key of ['@graph', 'mainEntity', 'partOfSeries', 'partOfSeason', 'video']) visit(item[key], depth + 1);
  }
  let remaining = 192 * 1024;
  for (const script of Array.from(document.querySelectorAll('script[type="application/ld+json"]')).slice(0, 12)) {
    const data = script.textContent;
    if (data.length > remaining) continue;
    remaining -= data.length;
    try { visit(JSON.parse(data)); } catch {}
  }
  const og = meta('og:type')?.trim().toLowerCase();
  if (og === 'article' || ['review','article','newsarticle','blogposting','reportagenewsarticle',
    'course','howto','searchresultspage','collectionpage','learningresource'].some(t=>types.has(t))) return null;
  const series = og === 'video.tv_show' || og === 'video.episode' || !!meta('video:series') ||
    ['tvseries','tvseason','tvepisode'].some(t=>types.has(t));
  return {series, descriptions, titles, list:types.has('itemlist')};
}

function hasPlayer(requireEpisode) {
  for (const media of document.querySelectorAll('video, iframe[src]')) {
    let episode = false;
    if (media.tagName === 'VIDEO') {
      if (media.loop && media.muted && !media.controls) continue;
    } else {
      const marker = [media.id, media.className, media.getAttribute('src')?.split(/[?#]/)[0]].join(' ');
      episode = /\/(?:episode|season|seriya|sezon)[\/_-]\d+/i.test(marker);
      if (!media.allowFullscreen && !/player|embed|kodik|vidsrc|videocdn|videoframe/i.test(marker) &&
          !media.closest('[data-player], [id*="player" i], [class*="player" i]')) continue;
    }
    const box = media.getBoundingClientRect();
    if (box.width < 220 || box.height < 116) continue;
    const style = getComputedStyle(media);
    if (style.visibility !== 'visible' || style.opacity === '0') continue;
    if (!requireEpisode || episode || document.querySelector(
      'select[name*="episode" i],select[name*="season" i],button[data-episode],[data-episode-number]'
    )) return true;
  }
  return false;
}

function seriesPage() {
  // A result page or a discussion is not a viewing session, even with embedded video.
  if (/(^|\.)(?:google\.[a-z.]+|yandex\.[a-z.]+|ya\.ru|bing\.com|duckduckgo\.com|search\.yahoo\.com|youtube\.com|youtu\.be|vk\.com|vkvideo\.ru|ok\.ru|reddit\.com|tiktok\.com|instagram\.com|facebook\.com|x\.com|twitter\.com|wikipedia\.org|github\.com|coursera\.org|udemy\.com|stepik\.org)$/.test(location.hostname)) return false;
  // Ignore query text. Hash routers can contain the actual path of an episode.
  let path = (location.pathname + (/^#!?\//.test(location.hash) ? location.hash.split('?')[0] : '')).slice(0, 1024);
  try { path = decodeURIComponent(path); } catch {}
  const host = location.hostname.replace(/\.+$/, '');
  // A featured episode in a mixed site's home-page carousel is not the page itself.
  const smotrim = /(^|\.)smotrim\.ru$/.test(host);
  if (smotrim && path === '/') return false;
  if (smotrim && /^\/serials(?:\/[a-z0-9-]+)?\/?$/i.test(path) && !/\/(?:news|reviews?|trailers?|articles?)\/?$/i.test(path)) return true;
  const showPage = smotrim && /^\/(?:brand|video)\/\d+\/?$/i.test(path);
  const animeItem = /^\/catalog\/item\/[^/]+\/?$/i.test(path);
  const episodeRoute = /\/(?:serials?|serialy|tv[-_]?series|tv[-_]?shows?|series|сериалы?)\/[^/ ]+/i.test(path);
  if (/\/(?:catalog|catalogue|browse|collections?|serials?|serialy|series|сериалы?|каталог)\/?$/i.test(path)) return false;
  path = words(path);
  if (/ (?:search|poisk|поиск|docs?|wiki|guide|reviews?|obzor|news|trailers?|treyler|blog|forum|recap|lessons?|courses?|tutorials?|articles?|podcasts?|collections?|podborki) /.test(path)) return false;
  const editorial = / (?:(?:видео)?обзор[а-я]*|рецензи[а-я]*|новост[а-я]*|стать[яеию]|трейлер[а-я]*|тизер[а-я]*|разбор[а-я]*|пересказ[а-я]*|реакци[а-я]*|обсужден[а-я]*|дат[аы] выхода|что посмотреть|где (?:можно )?(?:по)?смотреть|поиск|обучени[а-я]*|документаци[а-я]*|урок[а-я]*|видеокурс[а-я]*|лекци[а-я]*|онлайн курс|подкаст[а-я]*|reviews?|news|articles?|trailers?|recaps?|reactions?|tutorials?|courses?|lessons?|podcasts?|documentation|where to watch|release date) /;
  const listing = / (?:каталог|подборк[а-я]*|рейтинг сериалов|список сериалов|топ [0-9]+|лучшие сериалы|фильмы и сериалы|tv series list|best tv shows|top [0-9]+) /;
  const metadata = pageMetadata();
  if (!metadata || metadata.descriptions.some(text=>editorial.test(text))) return false;
  const title = [words((document.title || '').slice(0, 500)), ...metadata.titles].join(' ');
  if (editorial.test(title) || listing.test(title) || / (?:apple watch|xbox series) /.test(title)) return false;
  const episode = / (?:s[0-9]{1,2} ?e[0-9]{1,4}|(?:серия|эпизод|episode|seriya) [0-9]{1,4}|[0-9]{1,4} (?:я |й |ю )?(?:сери[яиюй]|эпизод[а-я]*|seriya)|все (?:серии|сезоны)|all episodes) /;
  const season = / (?:(?:сезон|season|sezon) [0-9]{1,2}|[0-9]{1,2}(?: й|st|nd|rd|th)? (?:сезон[а-я]*|season|sezon)) /;
  const category = / (?:(?:мини|мульт|теле)?сериал(?:ы|а|у|е|ом|ов|ам|ами|ах)?|serials?|serialy|tv ?shows?|tv ?series|series|seasons|episodes|дорам[а-я]*) /;
  const viewing = / (?:(?:по)?смотреть|плеер|смотри(?:те)?|просмотр[ау]?|онлайн|smotret|online|watch|stream(?:ing)?|player) /;
  // Some anime season pages build the player only when an episode is chosen.
  // Titles and the season slug still identify an individual show on mirrors.
  if (animeItem && (season.test(path) || episode.test(path)) &&
      (/(^|\.)yummyani\.me$/.test(host) || / (?:аниме|anime) /.test(title) && viewing.test(title))) return true;
  const titleSeries = category.test(title), routeSeries = category.test(path);
  const viewingIntent = viewing.test(title) || viewing.test(path);
  const numbered = episode.test(title) || episode.test(path) ||
    ((season.test(title) || season.test(path)) && (viewingIntent || titleSeries || routeSeries));
  if (!numbered && !metadata.series && /^ (?:все )?(?:сериалы|дорамы|tv shows) (?:онлайн |online |$)/.test(title)) return false;
  if (metadata.list && !metadata.series && !numbered && !episodeRoute) return false;
  // A site's generic blurb about its entire video library is weak evidence.
  // Require a specific show or episode and a separate streaming cue.
  const described = metadata.descriptions.some(text=>{
    if (listing.test(text)) return false;
    const show = / (?:(?:теле|мини|мульт)?сериал[ауе]?|дорам[ауые]|tv series|tv show) /.test(text);
    const episodeInfo = episode.test(text) || season.test(text);
    return (viewing.test(text) || viewingIntent) &&
      (episodeInfo || show || (category.test(text) && (titleSeries || routeSeries)));
  });
  const likely = metadata.series || numbered || episodeRoute || described ||
    ((titleSeries || routeSeries) && viewingIntent) || (titleSeries && routeSeries);
  // A generic streaming title can refer to a feature film. In that case
  // require explicit episode controls or a season/episode path in the player.
  if (!likely && !viewingIntent && !metadata.descriptions.some(text=>viewing.test(text))) return false;

  // Explicit episode pages can wait for a click before creating their player.
  // Smotrim uses video.movie for both standalone films and series landing pages.
  if (viewing.test(title) && (metadata.series || (showPage && (titleSeries || numbered)))) return true;
  if (numbered && routeSeries && / (?:смотреть|watch) /.test(title) && / (?:онлайн|online) /.test(title)) return true;
  return hasPlayer(!likely);
}

function pauseMedia() {
  document.querySelectorAll('video,audio').forEach(media=>{ try { media.pause(); } catch {} });
}

bridge.onMessage.addListener((message, sender, reply)=>{
  if (sender.id !== bridge.id || window !== window.top) return;
  if (message.type === 'timeback-block' && message.host === location.hostname) return pauseMedia();
  if (message.type !== 'timeback-series') return;
  const matched = seriesPage();
  reply(matched);
  if (!matched || !message.redirect) return;
  const url = new URL(message.redirect);
  if (url.href.split('#')[0] !== bridge.getURL('blocked.html')) return;
  if (document.visibilityState !== 'visible' || performance.getEntriesByType('navigation')[0]?.type !== 'navigate') {
    url.hash = url.hash.replace(/[&#]navigation=1$/, '');
  }
  pauseMedia();
  // Replace only this inspected document, not a tab that may since have navigated.
  location.replace(url.href);
});
