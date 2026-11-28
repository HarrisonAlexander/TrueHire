// Authored Questions (routes\review.ps1): everything accepted from the Review list, grouped by Category.
//   GET /api/authored -> { data_folder, questions, groups: [{category_id, category_name, questions}], error }
//   POST /api/authored/<id>/delete
// Reloads on authored_changed (accept / delete) and settings_changed (a new data folder).
'use strict';
(() => {
  const { el } = th;
  const host = document.getElementById('authored-groups');
  const empty = document.getElementById('authored-empty');
  const error = document.getElementById('authored-error');

  function item(q) {
    const li = el('li', 'item');
    const head = el('div', 'item-head');
    head.append(el('strong', '', q.probe), el('span', 'hint', 'accepted ' + new Date(q.accepted_at).toLocaleDateString()));
    const del = el('button', 'btn ghost', 'Delete'); del.type = 'button';
    del.addEventListener('click', async () => {
      if (!window.confirm('Delete this Authored Question? Kits that already use it keep their copy.')) return;
      del.disabled = true;
      try { await th.api('/api/authored/' + q.id + '/delete'); } catch (e) { th.toast(e.message); del.disabled = false; }
    });
    const actions = el('div', 'review-actions'); actions.append(del);
    li.append(head, el('p', 'guide', q.guide), actions);
    return li;
  }

  async function load() {
    try {
      const r = await th.get('/api/authored');
      error.hidden = !r.error; error.textContent = r.error || '';
      host.replaceChildren(...r.groups.map(g => {
        const section = el('section', 'authored-group');
        const list = el('ul', 'item-list');
        list.append(...g.questions.map(item));
        section.append(el('h3', '', g.category_name + ' (' + g.questions.length + ')'), list);
        return section;
      }));
      empty.hidden = r.questions.length > 0;
    } catch (e) { th.toast('Authored Questions: ' + e.message); }
  }

  th.on('authored_changed', load);
  th.on('settings_changed', load);
  th.ready.then(load);
})();
