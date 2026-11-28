// AI engines: status list and API keys in the Settings dialog, and the engine list the chat picker uses.
//   nw.ai.load(refresh) -> GET /api/ai ({ setting, engine, engines: [{engine, label, kind, available, status_label, detail, model}] })
//   nw.ai.onChange(fn)  -> called with that object whenever it is reloaded
'use strict';
(() => {
  const { el } = nw;
  const list = document.getElementById('ai-engines');
  const keysBox = document.getElementById('ai-keys');
  const listeners = [];
  let last = null;

  async function load(refresh) {
    last = await nw.get('/api/ai' + (refresh ? '?refresh=1' : ''));
    drawEngines(last);
    listeners.forEach(fn => { try { fn(last); } catch (e) { console.error(e); } });
    return last;
  }

  function drawEngines(ai) {
    list.replaceChildren();
    ai.engines.forEach(e => {
      const li = el('li');
      li.append(el('span', 'dot ' + (e.available ? 'ok' : 'off')), el('strong', '', e.label),
        el('span', 'hint', e.status_label + (e.detail && e.detail !== e.status_label ? ' - ' + e.detail : '')));
      if (e.engine === ai.engine) li.append(el('span', 'pill on', ai.setting === 'auto' ? 'default (auto)' : 'default'));
      list.append(li);
    });
  }

  function drawKeys(view) {
    keysBox.replaceChildren();
    view.providers.forEach(p => {
      const row = el('div', 'key-row');
      const input = el('input'); input.type = 'password'; input.autocomplete = 'new-password';
      input.placeholder = p.has_key ? p.masked + ' (saved)' : 'paste a key';
      const result = el('span', 'hint');
      const save = el('button', 'btn', 'Save'), test = el('button', 'btn ghost', 'Test'), del = el('button', 'btn ghost', 'Delete');
      save.type = test.type = del.type = 'button';
      del.disabled = !p.has_key;
      save.addEventListener('click', async () => {
        if (!input.value.trim()) { input.focus(); return; }
        try { drawKeys(await nw.api('/api/ai/keys/' + p.provider, { key: input.value })); await load(); }
        catch (e) { result.textContent = e.message; }
      });
      test.addEventListener('click', async () => {
        result.textContent = 'testing...';
        try {
          const r = await nw.api('/api/ai/keys/' + p.provider + '/test', input.value.trim() ? { key: input.value } : {});
          result.textContent = r.ok ? 'works' : r.error; result.className = 'hint ' + (r.ok ? 'ok' : 'fail');
        } catch (e) { result.textContent = e.message; result.className = 'hint fail'; }
      });
      del.addEventListener('click', async () => {
        try { drawKeys(await nw.api('/api/ai/keys/' + p.provider + '/delete')); await load(); } catch (e) { nw.toast(e.message); }
      });
      const label = el('span', 'key-label', p.label);
      row.append(label, input, save, test, del, result);
      keysBox.append(row);
    });
  }

  document.getElementById('ai-refresh').addEventListener('click', async ev => {
    ev.target.disabled = true; ev.target.textContent = 'Checking...';
    try { await load(true); } catch (e) { nw.toast(e.message); }
    finally { ev.target.disabled = false; ev.target.textContent = 'Re-check engines'; }
  });

  // Refresh when the Settings dialog opens, and after any setting changes (engine, paths, models).
  document.getElementById('open-settings').addEventListener('click', () => {
    load().catch(e => nw.toast('AI: ' + e.message));
    nw.get('/api/ai/keys').then(drawKeys).catch(() => {});
  });
  nw.on('settings_changed', () => { load().catch(() => {}); });

  nw.ai = { load, onChange: fn => { listeners.push(fn); if (last) fn(last); }, get current() { return last; } };
  nw.ready.then(() => load().catch(e => nw.toast('AI engines: ' + e.message)));
})();
