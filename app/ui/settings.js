// Settings dialog: one field per declared setting (GET /api/settings returns values + schema), saved on change.
// Also the Secrets list (masked) and form. settings_changed events apply UI settings live (ui.density here).
'use strict';
(() => {
  const { el } = nw;
  const dlg = document.getElementById('settings');
  const body = document.getElementById('settings-body');
  const secretList = document.getElementById('secret-list');
  const words = { ai: 'AI', ui: 'UI', api: 'API' };
  const pretty = s => s.split('_').map((w, i) => words[w] || (i ? w : w.charAt(0).toUpperCase() + w.slice(1))).join(' ');

  function applyUi(values) {
    document.documentElement.dataset.density = (values.ui && values.ui.density) || 'comfortable';
  }

  async function save(section, name, value, input) {
    try { const r = await nw.api('/api/settings', { [section]: { [name]: value } }); applyUi(r.values); input.classList.remove('bad'); }
    catch (e) { input.classList.add('bad'); nw.toast(e.message); }
  }

  function field(section, name, value, schema) {
    const row = el('label', 'field');
    row.append(el('span', '', pretty(name)));
    let input;
    if (schema.type === 'bool') {
      input = el('input'); input.type = 'checkbox'; input.checked = !!value;
      input.addEventListener('change', () => save(section, name, input.checked, input));
      row.classList.add('check');
    } else if (schema.allowed && schema.allowed.length) {
      input = el('select');
      schema.allowed.forEach(v => { const o = el('option', '', v); o.value = v; o.selected = v === value; input.append(o); });
      input.addEventListener('change', () => save(section, name, input.value, input));
    } else if (schema.type === 'string' && String(schema.default).length > 60) {   // long text, e.g. ai.system_prompt
      input = el('textarea'); input.rows = 3; input.value = value;
      input.addEventListener('change', () => save(section, name, input.value, input));
    } else {
      input = el('input'); input.type = schema.type === 'number' ? 'number' : 'text'; input.value = value;
      if (schema.type === 'number') input.min = 0;
      input.addEventListener('change', () => save(section, name, schema.type === 'number' ? Number(input.value) : input.value, input));
    }
    row.append(input);
    return row;
  }

  async function loadSettings() {
    const r = await nw.get('/api/settings');
    applyUi(r.values);
    body.replaceChildren();
    Object.keys(r.schema).forEach(section => {
      const fs = el('fieldset');
      fs.append(el('legend', '', pretty(section)));
      Object.keys(r.schema[section]).forEach(name => fs.append(field(section, name, r.values[section][name], r.schema[section][name])));
      body.append(fs);
    });
  }

  function drawSecrets(secrets) {
    secretList.replaceChildren();
    if (!secrets.length) { secretList.append(el('li', 'hint', 'No secrets saved.')); return; }
    secrets.forEach(s => {
      const li = el('li');
      const del = el('button', 'btn ghost', 'Delete');
      del.addEventListener('click', async () => {
        try { drawSecrets((await nw.api('/api/secrets/' + encodeURIComponent(s.name) + '/delete')).secrets); } catch (e) { nw.toast(e.message); }
      });
      li.append(el('code', '', s.name), el('span', 'hint', s.masked), del);
      secretList.append(li);
    });
  }

  document.getElementById('secret-form').addEventListener('submit', async ev => {
    ev.preventDefault();
    const name = document.getElementById('secret-name'), value = document.getElementById('secret-value');
    try { drawSecrets((await nw.api('/api/secrets/' + encodeURIComponent(name.value), { value: value.value })).secrets); name.value = value.value = ''; }
    catch (e) { nw.toast(e.message); }
  });

  document.getElementById('open-settings').addEventListener('click', async () => {
    try { await loadSettings(); drawSecrets((await nw.get('/api/secrets')).secrets); dlg.showModal(); }
    catch (e) { nw.toast('Settings: ' + e.message); }
  });

  nw.on('settings_changed', d => applyUi(d.values));
  nw.ready.then(() => nw.get('/api/settings').then(r => applyUi(r.values)).catch(() => {}));
})();
