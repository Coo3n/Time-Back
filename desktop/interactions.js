'use strict';

(() => {
  const device = document.querySelector('.device');

  // Native :active handles pointing devices and Space. Enter fires a click
  // on keydown without an active frame in WebKit. Give it the same brief tint.
  let previous, expiry;
  function release() {
    clearTimeout(expiry);
    previous?.removeAttribute('data-key-press');
    previous = null;
  }
  device.addEventListener('keydown', event => {
    if (event.key !== 'Enter' || event.repeat || event.altKey || event.metaKey || event.ctrlKey) return;
    const target = event.target.closest('button:enabled,summary');
    if (!target || target.closest('[inert],[aria-disabled=true],.chrome')) return;
    release();
    previous = target;
    target.setAttribute('data-key-press', '');
    expiry = setTimeout(release, 110);
  }, true);
  window.addEventListener('blur', release);

  // Popovers can appear in the same space as a previous notification.
  device.addEventListener('click', event => {
    if (event.target.closest('button[aria-haspopup],.row-remove')) dismissToast();
  }, true);
})();
