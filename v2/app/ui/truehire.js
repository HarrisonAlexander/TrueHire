// TrueHire data, read-only: the Catalog's Categories (GET /api/catalog) and v1's Requisitions (GET /api/requisitions).
// The Requisitions reload whenever a setting changes, so a new data folder shows without a restart.
'use strict';
(() => {
  const { el } = th;
  const catalogList = document.getElementById('catalog-list');
  const reqList = document.getElementById('requisition-list');
  const reqEmpty = document.getElementById('requisitions-empty');
  const reqError = document.getElementById('requisitions-error');
  const folder = document.getElementById('data-folder');

  async function loadCatalog() {
    try {
      const r = await th.get('/api/catalog');
      catalogList.replaceChildren(...r.categories.map(c => {
        const li = el('li', 'item');
        li.append(el('strong', '', c.name), el('p', 'hint', c.description));
        return li;
      }));
    } catch (e) { catalogList.replaceChildren(el('li', 'note fail', 'The Catalog could not be read: ' + e.message)); }
  }

  async function loadRequisitions() {
    try {
      const r = await th.get('/api/requisitions');
      folder.textContent = r.data_folder;
      reqError.hidden = !r.error; reqError.textContent = r.error || '';
      reqList.replaceChildren(...r.requisitions.map(q => {
        const li = el('li', 'item');
        const head = el('div', 'item-head');
        head.append(el('strong', '', q.title || '(untitled)'), el('span', 'pill', q.status || 'Draft'));
        const facts = [q.req_number, q.department, q.location,
          q.openings ? q.openings + (q.openings === 1 ? ' opening' : ' openings') : '',
          q.target_hire_date ? 'target ' + q.target_hire_date : ''].filter(Boolean).join(' - ');
        li.append(head, el('p', 'hint', facts));
        return li;
      }));
      reqEmpty.hidden = r.requisitions.length > 0;
      reqEmpty.textContent = r.folder_exists
        ? 'No Requisitions in this folder yet. Open one in TrueHire first.'
        : 'This folder does not exist. Check the TrueHire data folder in Settings.';
    } catch (e) { th.toast('Requisitions: ' + e.message); }
  }

  th.on('settings_changed', () => { loadRequisitions(); });
  th.ready.then(() => { loadCatalog(); loadRequisitions(); });
})();
