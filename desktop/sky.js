'use strict';
// renderHome runs on the foreground refresh, including after sleep and time-zone changes.
function setSky(date = new Date()) {
  const hour = date.getHours();
  const scene = hour < 5 || hour >= 21 ? 'night' : hour < 11 ? 'morning' : hour < 17 ? 'day' : 'sunset';
  const home = document.getElementById('home');
  if (home.dataset.sky !== scene) home.dataset.sky = scene;
}
