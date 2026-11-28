// Side panel: a plain GET route rendered as a definition list, refreshed every 30 s.
'use strict';
(() => {
  const dl = document.getElementById('system-facts');
  const rows = [
    ['Computer', s => s.computer], ['User', s => s.user],
    ['Windows', s => [s.os, s.display_version].filter(Boolean).join(' ')], ['Build', s => s.build],
    ['Uptime', s => s.uptime_days !== null ? s.uptime_days + ' days' : null],
    ['Elevated', s => s.elevated ? 'yes (admin)' : 'no'],
    ['PowerShell', s => s.powershell], ['WebView2', s => s.webview2 || 'not installed'],
    ['App', s => 'v' + s.version], ['Data', s => s.data_dir]
  ];
  async function load() {
    try {
      const s = await th.get('/api/system');
      dl.replaceChildren();
      rows.forEach(([k, f]) => { dl.append(th.el('dt', '', k), th.el('dd', '', f(s) ?? '-')); });
    } catch (e) { console.error('system panel:', e.message); dl.replaceChildren(th.el('dd', 'hint', 'Unavailable: ' + e.message)); }
  }
  th.ready.then(() => { load(); setInterval(load, 30000); });
})();
