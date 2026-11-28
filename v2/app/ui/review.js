// Working the Review list (routes\review.ps1): Edit, Accept and Reject on each Suggestion that generator.js renders.
//   POST /api/review/<id> {probe, guide}         save an edit
//   POST /api/review/<id>/accept {probe?, guide?} accept (with an unsaved edit, if the editor is open)
//   POST /api/review/<id>/reject                  delete for good
// The list reloads on the review_changed event, which every one of these emits.
'use strict';
(() => {
  const { el } = th;

  function button(text, cls, fn) {
    const b = el('button', 'btn ' + (cls || ''), text); b.type = 'button';
    b.addEventListener('click', fn);
    return b;
  }

  th.reviewItem = (li, s) => {
    const actions = el('div', 'review-actions');
    let editor = null;
    const busy = on => actions.querySelectorAll('button').forEach(b => { b.disabled = on; });

    async function run(fn) {
      busy(true);
      try { await fn(); } catch (e) { th.toast(e.message); busy(false); }
    }
    function openEditor() {
      if (editor) return;
      const probe = el('textarea', 'review-probe'); probe.value = s.probe; probe.rows = 2;
      const guide = el('textarea', 'review-guide'); guide.value = s.guide; guide.rows = 3;
      const lp = el('label', '', 'Probe'); lp.append(probe);
      const lg = el('label', '', 'Guide'); lg.append(guide);
      const row = el('div', 'review-edit-actions');
      row.append(button('Save', 'primary', () => run(() => th.api('/api/review/' + s.id, { probe: probe.value, guide: guide.value }))),
        button('Cancel', 'ghost', () => { editor.remove(); editor = null; editBtn.hidden = false; }));
      editor = el('div', 'review-editor'); editor.append(lp, lg, row);
      li.insertBefore(editor, actions);
      editBtn.hidden = true; probe.focus();
    }
    const editBtn = button('Edit', 'ghost', openEditor);
    actions.append(
      editBtn,
      button('Accept', 'primary', () => run(() => {
        const body = editor ? { probe: editor.querySelector('.review-probe').value, guide: editor.querySelector('.review-guide').value } : {};
        return th.api('/api/review/' + s.id + '/accept', body).then(() => th.toast('Added to Authored Questions.'));
      })),
      button('Reject', 'ghost', () => {
        if (!window.confirm('Reject this Suggestion? It will be deleted.')) return;
        run(() => th.api('/api/review/' + s.id + '/reject'));
      }));
    li.append(actions);
  };
})();
