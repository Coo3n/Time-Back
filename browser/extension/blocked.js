'use strict';

const params = new URLSearchParams(location.hash.slice(1));
const reason = params.get('reason');
const at = Number(params.get('at')) * 1000;

function updatePage() {
  const now = new Date();
  const hour = now.getHours();
  document.documentElement.dataset.scene = hour < 5 || hour >= 21 ? 'night' :
    hour < 11 ? 'morning' : hour < 17 ? 'day' : 'sunset';

  const copy = document.querySelector('p');
  copy.hidden = !['limit','schedule'].includes(reason) || !(now < at && at <= now.getTime() + 8 * 86400000);
  if (copy.hidden) return;
  const date = new Date(at);
  const day = date.toLocaleDateString('ru-RU', {day:'numeric', month:'long'});
  const time = date.toLocaleTimeString('ru-RU', {hour:'2-digit', minute:'2-digit', hour12:false});
  const label = document.createElement('strong');
  label.textContent = date.toDateString() === now.toDateString() ? 'с ' + time : day + ' в ' + time;
  if (reason === 'limit') document.querySelector('h1').textContent = 'Лимит исчерпан';
  copy.replaceChildren('Доступ ', label);
}
updatePage();
document.addEventListener('visibilitychange', updatePage);
setInterval(updatePage, 60000);

// Consume the navigation marker once. Refreshing, restoring history,
// or just switching to a background tab never generates a fresh attempt.
if (params.get('navigation') === '1' && window === window.top) {
  const navigation = performance.getEntriesByType('navigation')[0];
  const consume = () => {
    params.delete('navigation');
    history.replaceState(null, '', location.pathname + (params.size ? '#' + params : ''));
  };
  if (navigation?.type === 'navigate' && document.visibilityState === 'visible' &&
      globalThis.chrome?.runtime?.id && location.protocol === 'chrome-extension:') {
    chrome.runtime.sendMessage({type:'site-attempt'}).catch(()=>{}).finally(consume);
  } else consume();
}
