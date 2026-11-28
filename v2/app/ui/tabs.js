// Centre tabs (Catalog | Requisitions). th.showTab('requisitions') switches from code; the choice is remembered per viewer.
'use strict';
(() => {
  const KEY = 'th.tab';
  const tabs = [...document.querySelectorAll('.tab')];
  const views = Object.fromEntries(tabs.map(t => [t.dataset.tab, document.getElementById('view-' + t.dataset.tab)]));
  function show(name) {
    if (!views[name]) name = tabs[0].dataset.tab;
    tabs.forEach(t => {
      const on = t.dataset.tab === name;
      t.setAttribute('aria-selected', String(on));
      views[t.dataset.tab].hidden = !on;
    });
    try { localStorage.setItem(KEY, name); } catch (e) { /* per-view only */ }
  }
  tabs.forEach(t => t.addEventListener('click', () => show(t.dataset.tab)));
  let saved = tabs[0].dataset.tab;
  try { saved = localStorage.getItem(KEY) || saved; } catch (e) { /* default */ }
  show(saved);
  th.showTab = show;
  th.currentTab = () => (tabs.find(t => t.getAttribute('aria-selected') === 'true') || tabs[0]).dataset.tab;
})();
