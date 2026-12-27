'use strict';

const box = document.getElementById('downloads');
const choose = document.getElementById('switch');
const promptText = document.getElementById('prompt');
const buttons = [...box.querySelectorAll('a')];
const labels = buttons.map(button => button.lastElementChild.innerHTML);
const hints = navigator.userAgentData;
const ua = navigator.userAgent;

function detect() {
  if (hints?.mobile || /Android|iPhone|iPad|iPod|Mobile/i.test(ua)) return 'all';
  if (/Macintosh/i.test(ua) && navigator.maxTouchPoints > 0) return 'all';
  const platform = /Macintosh|Windows|Linux|X11/i.test(ua) ? ua : hints?.platform || ua;
  if (/Windows/i.test(platform) && /Win64|x64|WOW64/i.test(ua) && !/ARM/i.test(ua)) return 'win';
  if (/macOS|Macintosh/i.test(platform)) return 'mac';
  return 'all';
}

let recommended = detect();

function show(view) {
  box.dataset.view = view;
  const specific = view !== 'mac' && view !== 'all';
  promptText.hidden = specific;
  promptText.textContent = view === 'mac' ? 'Скачать для Mac' : 'Скачать для компьютера';
  document.getElementById('chip').hidden = view !== 'mac';
  buttons.forEach((button, index) => {
    const target = button.dataset.for;
    button.hidden = view !== 'all' && view !== target && !(view === 'mac' && target !== 'win');
    const label = button.lastElementChild;
    if (specific && !button.hidden) {
      label.textContent = target === 'win' ? 'Скачать для Windows x64' :
        'Скачать для Mac · ' + (target === 'arm' ? 'Apple Silicon' : 'Intel');
    } else {
      label.innerHTML = labels[index];
    }
  });
  choose.hidden = recommended === 'all';
  choose.textContent = view === 'all' ? 'Моя версия' : 'Другие версии';
}

show(recommended);
if (recommended === 'win') document.getElementById('preview').src = 'windows.png';
choose.addEventListener('click', () => show(box.dataset.view === 'all' ? recommended : 'all'));

// Safari's “Intel Mac OS X” token is also present on Apple Silicon.
async function detectChip() {
  if (recommended !== 'mac' || !hints?.getHighEntropyValues) return;
  try {
    const {architecture} = await hints.getHighEntropyValues(['architecture']);
    if (architecture !== 'arm' && architecture !== 'x86') return;
    recommended = architecture === 'arm' ? 'arm' : 'intel';
    if (box.dataset.view === 'mac' && !box.matches(':focus-within, :hover')) show(recommended);
  } catch {
    // When browser privacy settings suppress hardware hints, keep both options.
  }
}
detectChip();
