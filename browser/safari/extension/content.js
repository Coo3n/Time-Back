(globalThis.chrome || globalThis.browser).runtime.onMessage.addListener(message => {
  if (message.type === 'timeback-block') {
    document.querySelectorAll('video,audio').forEach(media => { try { media.pause(); } catch {} });
  }
});
