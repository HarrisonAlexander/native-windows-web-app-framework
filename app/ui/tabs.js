// Centre tabs (Chat | Jobs). nw.showTab('jobs') switches from code; the choice is remembered per viewer.
'use strict';
(() => {
  const KEY = 'nw.tab';
  const tabs = [...document.querySelectorAll('.tab')];
  const views = { chat: document.getElementById('view-chat'), jobs: document.getElementById('jobs') };
  function show(name) {
    tabs.forEach(t => {
      const on = t.dataset.tab === name;
      t.setAttribute('aria-selected', String(on));
      views[t.dataset.tab].hidden = !on;
    });
    try { localStorage.setItem(KEY, name); } catch (e) { /* per-view only */ }
  }
  tabs.forEach(t => t.addEventListener('click', () => show(t.dataset.tab)));
  let saved = 'chat';
  try { if (localStorage.getItem(KEY) === 'jobs') saved = 'jobs'; } catch (e) { /* default */ }
  show(saved);
  nw.showTab = show;
  nw.currentTab = () => (tabs.find(t => t.getAttribute('aria-selected') === 'true') || tabs[0]).dataset.tab;
})();
