// The question generator and the Review list (routes\generator.ps1).
//   POST /api/generate {category_id, requisition_id?, count, engine?} -> 202; then generate_started / generate_retry /
//   generate_done {status ok|error|timeout|cancelled, added, error}. POST /api/generate/cancel stops it.
//   GET /api/review -> { data_folder, suggestions: [{id, category_id, category_name, probe, guide, ...}], error }
'use strict';
(() => {
  const { el } = th;
  const form = document.getElementById('gen-form');
  const category = document.getElementById('gen-category');
  const requisition = document.getElementById('gen-requisition');
  const count = document.getElementById('gen-count');
  const start = document.getElementById('gen-start');
  const cancel = document.getElementById('gen-cancel');
  const engineLine = document.getElementById('gen-engine');
  const status = document.getElementById('gen-status');
  const list = document.getElementById('review-list');
  const empty = document.getElementById('review-empty');
  const reviewError = document.getElementById('review-error');

  function setBusy(busy) {
    start.disabled = busy; cancel.hidden = !busy; cancel.disabled = false;
    [category, requisition, count].forEach(c => { c.disabled = busy; });
  }
  function say(text, fail) { status.textContent = text || ''; status.className = 'note' + (fail ? ' fail' : ''); }

  async function loadChoices() {
    try {
      const c = await th.get('/api/catalog');
      const keep = category.value;
      category.replaceChildren(...c.categories.map(x => { const o = el('option', '', x.name); o.value = x.id; return o; }));
      if (keep) category.value = keep;
    } catch (e) { say('The Catalog could not be read: ' + e.message, true); }
    try {
      const r = await th.get('/api/requisitions');
      const keep = requisition.value;
      const none = el('option', '', 'None'); none.value = '';
      requisition.replaceChildren(none, ...r.requisitions.map(q => {
        const o = el('option', '', (q.title || '(untitled)') + (q.req_number ? ' (' + q.req_number + ')' : '')); o.value = q.id; return o;
      }));
      requisition.value = keep;
      if (requisition.value !== keep) requisition.value = '';
    } catch (e) { /* the Requisition is optional */ }
  }

  async function loadReview() {
    try {
      const r = await th.get('/api/review');
      reviewError.hidden = !r.error; reviewError.textContent = r.error || '';
      list.replaceChildren(...r.suggestions.map(s => {
        const li = el('li', 'item'); li.dataset.id = s.id;
        const head = el('div', 'item-head');
        head.append(el('strong', '', s.probe), el('span', 'pill', s.category_name || s.category_id));
        li.append(head, el('p', 'guide', s.guide));
        // Flags (ticket 04, core\Flags.ps1) warn and never block.
        (s.flags || []).forEach(f => {
          const label = f.kind === 'risky' ? 'Risky topic' : 'Near-duplicate';
          const p = el('p', 'flag ' + (f.kind === 'risky' ? 'risky' : 'duplicate'));
          p.append(el('span', 'pill', label), document.createTextNode(' ' + (f.reason || '')));
          li.append(p);
        });
        if (s.requisition_title) li.append(el('p', 'hint', 'For ' + s.requisition_title));
        if (th.reviewItem) th.reviewItem(li, s);   // edit / accept / reject buttons (review.js)
        return li;
      }));
      empty.hidden = r.suggestions.length > 0;
    } catch (e) { th.toast('Review list: ' + e.message); }
  }

  function showEngine(ai) {
    const e = ai.engines.find(x => x.engine === ai.engine);
    if (!e) { engineLine.textContent = 'No AI engine is available. Add an Anthropic API key in Settings.'; return; }
    engineLine.textContent = 'Using ' + e.label + (e.available ? '' : ' - ' + e.status_label + '. ' + (e.detail || ''));
  }

  form.addEventListener('submit', async ev => {
    ev.preventDefault();
    const n = Number(count.value);
    if (!Number.isInteger(n) || n < 1 || n > 10) { say('Choose a number from 1 to 10.', true); count.focus(); return; }
    setBusy(true); say('Asking the AI...');
    try {
      await th.api('/api/generate', { category_id: category.value, requisition_id: requisition.value || null, count: n });
    } catch (e) { setBusy(false); say(e.message, true); }
  });

  cancel.addEventListener('click', async () => {
    cancel.disabled = true;
    try { await th.api('/api/generate/cancel'); } catch (e) { th.toast(e.message); }
  });

  th.on('generate_started', d => { setBusy(true); say('Asking ' + d.label + ' for ' + d.count + ' ' + d.category_name + ' Questions...'); });
  th.on('generate_retry', () => { say('The reply could not be read; asking once more...'); });
  th.on('generate_done', d => {
    setBusy(false);
    if (d.status === 'ok') say(d.added + (d.added === 1 ? ' Suggestion' : ' Suggestions') + ' added to the Review list.');
    else if (d.status === 'cancelled') say('Cancelled. Nothing was saved.');
    else say(d.error || 'The generation failed.', true);
  });
  th.on('review_changed', loadReview);
  th.on('settings_changed', () => { loadChoices(); loadReview(); });

  th.ai.onChange(showEngine);
  th.ready.then(async () => {
    loadChoices(); loadReview();
    try { setBusy((await th.get('/api/generate')).busy); } catch (e) { /* not busy */ }
  });
})();
