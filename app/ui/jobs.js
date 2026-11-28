// Actions (left) and job cards (centre). A card is drawn from job_started and updated by the job_* events, so a page
// reload replays every job of this launch from the event log.
'use strict';
(() => {
  const { el } = nw;
  const list = document.getElementById('action-list');
  const feed = document.getElementById('jobs');
  const cards = new Map();   // job id -> { root, status, actions, out }

  // ---- actions ------------------------------------------------------------------------------------------------
  function actionForm(a) {
    const form = el('form', 'action');
    form.append(el('div', 'action-label', a.label));
    if (a.description) form.append(el('div', 'hint', a.description));
    const inputs = {};
    (a.parameters || []).forEach(p => {
      const lab = el('label', 'field');
      lab.append(el('span', '', p.label || p.name));
      let i;
      if (p.options && p.options.length) {   // -Parameters @{ ...; options = @('a', 'b') } draws a select
        i = el('select');
        p.options.forEach(v => { const o = el('option', '', v === '' ? '(default)' : v); o.value = v; i.append(o); });
        i.value = p.default ?? '';
      } else {
        i = el('input');
        i.type = p.type === 'int' ? 'number' : 'text';
        i.value = p.default !== undefined && p.default !== null ? p.default : '';
      }
      inputs[p.name] = i; lab.append(i); form.append(lab);
    });
    const run = el('button', 'btn primary', a.confirm ? 'Run (asks first)' : 'Run');
    run.type = 'submit';
    form.append(run);
    form.addEventListener('submit', async ev => {
      ev.preventDefault();
      const args = {};
      Object.entries(inputs).forEach(([k, i]) => { args[k] = i.type === 'number' ? Number(i.value) : i.value; });
      run.disabled = true;
      try { await nw.api('/api/jobs', { action: a.name, arguments: args }); if (nw.showTab) nw.showTab('jobs'); }
      catch (e) { nw.toast(a.label + ': ' + e.message); }
      finally { run.disabled = false; }
    });
    return form;
  }

  nw.ready.then(async () => {
    try { (await nw.get('/api/actions')).actions.forEach(a => list.append(actionForm(a))); }
    catch (e) { nw.toast('Actions: ' + e.message); }
  });

  // ---- job cards ----------------------------------------------------------------------------------------------
  function setButtons(c, buttons) {
    c.actions.replaceChildren();
    buttons.forEach(([label, verb, cls]) => {
      const b = el('button', 'btn ' + (cls || ''), label);
      b.addEventListener('click', async () => {
        c.actions.querySelectorAll('button').forEach(x => { x.disabled = true; });
        try { await nw.api('/api/jobs/' + c.id + '/' + verb); }
        catch (e) { nw.toast(label + ': ' + e.message); c.actions.querySelectorAll('button').forEach(x => { x.disabled = false; }); }
      });
      c.actions.append(b);
    });
  }
  function setStatus(c, text, cls) { c.status.textContent = text; c.status.className = 'status ' + (cls || ''); c.root.dataset.status = text; }
  // Tab badge = jobs not finished yet (derived from events, so it is right after a reload too).
  const running = new Set();
  function badge() { const b = document.getElementById('jobs-badge'); if (!b) return; b.textContent = running.size; b.hidden = !running.size; }
  nw.on('job_started', d => { running.add(d.id); badge(); });
  nw.on('job_done', d => { running.delete(d.id); badge(); });

  nw.on('job_started', d => {
    document.getElementById('jobs-empty')?.remove();
    const root = el('section', 'card');
    const head = el('header');
    const status = el('span', 'status');
    head.append(el('strong', '', d.label), status);
    const cmd = el('code', 'cmd', d.command);
    const actions = el('div', 'actions');
    const out = el('pre');
    root.append(head, cmd, actions, out);
    const c = { id: d.id, root, status, actions, out };
    cards.set(d.id, c);
    setStatus(c, d.confirm ? 'pending' : 'running');
    setButtons(c, [['Cancel', 'cancel']]);
    feed.prepend(root);
  });

  nw.on('job_confirm', d => {
    const c = cards.get(d.id); if (!c) return;
    setStatus(c, 'awaiting approval', 'wait');
    setButtons(c, [['Approve', 'approve', 'primary'], ['Deny', 'deny']]);
  });

  nw.on('job_decided', d => {
    const c = cards.get(d.id); if (!c) return;
    if (d.decision === 'approved') { setStatus(c, 'running'); setButtons(c, [['Cancel', 'cancel']]); }
    else setButtons(c, []);
  });

  nw.on('job_output', d => {
    const c = cards.get(d.id); if (!c) return;
    // Append, never `textContent +=` (re-copies the whole output per line), and scroll at most once per frame:
    // thousands of lines otherwise freeze the page long enough to miss heartbeats.
    c.out.append(d.line + '\n');
    if (!c.scrollQueued) {
      c.scrollQueued = true;
      requestAnimationFrame(() => { c.scrollQueued = false; c.out.scrollTop = c.out.scrollHeight; });
    }
  });

  nw.on('job_done', d => {
    const c = cards.get(d.id); if (!c) return;
    const ok = d.status === 'ok';
    setStatus(c, ok ? 'done' : d.status + (d.exit_code !== null && d.exit_code !== undefined && !ok ? ' (exit ' + d.exit_code + ')' : ''), ok ? 'ok' : 'fail');
    setButtons(c, []);
    if (d.message) c.root.insertBefore(el('div', 'note fail', d.message), c.actions);
  });
})();
