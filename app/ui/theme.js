// Theme: dark by default, light on request. Loaded in <head> so the saved theme applies before first paint.
// The choice is per viewer (localStorage 'nw.theme' = 'light' | 'dark'); colours are CSS tokens in app.css.
'use strict';
(() => {
  const KEY = 'nw.theme', root = document.documentElement;
  let current = 'dark';
  try { if (localStorage.getItem(KEY) === 'light') current = 'light'; } catch (e) { /* storage blocked: dark */ }
  function apply() {
    if (current === 'light') root.setAttribute('data-theme', 'light'); else root.removeAttribute('data-theme');
    const b = document.getElementById('theme-toggle');
    if (b) { b.textContent = current === 'light' ? 'Dark theme' : 'Light theme'; b.setAttribute('aria-pressed', String(current === 'light')); }
  }
  apply();
  document.addEventListener('DOMContentLoaded', () => {
    apply();
    const b = document.getElementById('theme-toggle');
    if (b) b.addEventListener('click', () => {
      current = current === 'light' ? 'dark' : 'light';
      try { localStorage.setItem(KEY, current); } catch (e) { /* still switch for this view */ }
      apply();
    });
  });
})();
