// NativeApp UI core: heartbeat, token, API helpers, and the event stream. Feature scripts (jobs.js, system.js, ...)
// load after this file and use the `nw` object:
//   nw.on('job_output', data => ...)    render a server event (Add-NwEvent 'job_output' @{...})
//   await nw.get('/api/system')         GET JSON
//   await nw.api('/api/jobs', {...})    POST JSON with the token header; throws Error(message) on a non-2xx answer
//   nw.ready.then(boot => ...)          after /api/bootstrap (boot = { token, title, version, window })
//   nw.el('div', 'cls', 'text'), nw.toast('message')
// The stream connects on DOMContentLoaded, i.e. after every feature script has registered its handlers.
'use strict';

// Heartbeat first: the server exits if it stops hearing from this page (and from the window host).
const beat = () => fetch('/api/heartbeat', { cache: 'no-store' }).catch(() => {});
beat(); setInterval(beat, 3000);

window.nw = (() => {
  const handlers = new Map();   // event type -> [fn]
  let token = null, resolveReady;
  const ready = new Promise(r => { resolveReady = r; });

  async function request(method, path, body) {
    const r = await fetch(path, {
      method, cache: 'no-store',
      headers: method === 'GET' ? {} : { 'Content-Type': 'application/json', 'X-NW-Token': token },
      body: method === 'GET' ? undefined : JSON.stringify(body || {})
    });
    let json = null; try { json = await r.json(); } catch (e) { /* empty or not JSON */ }
    if (!r.ok) throw new Error((json && json.error) || (path + ' -> ' + r.status));
    return json;
  }

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text !== undefined && text !== null) e.textContent = text;
    return e;
  }

  let toastTimer = null;
  function toast(message) {
    const t = document.getElementById('toast');
    t.textContent = message; t.hidden = false;
    clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.hidden = true; }, 4000);
  }

  function on(type, fn) {
    if (!handlers.has(type)) handlers.set(type, []);
    handlers.get(type).push(fn);
  }

  function connect() {
    const es = new EventSource('/api/events');
    const pill = (text, cls) => { const c = document.getElementById('conn'); if (c.textContent !== text) { c.textContent = text; c.className = 'pill ' + cls; } };
    const up = () => pill('connected', 'on');
    es.onopen = up;
    es.onerror = () => { if (es.readyState === EventSource.CLOSED) pill('disconnected', 'off'); else pill('reconnecting', 'wait'); };
    handlers.forEach((fns, type) => es.addEventListener(type, e => {
      up();   // any event proves the stream is live, even if onopen was missed
      const m = JSON.parse(e.data);
      fns.forEach(fn => { try { fn(m.data, m); } catch (err) { console.error(type, err); } });
    }));
  }

  document.addEventListener('DOMContentLoaded', async () => {
    try {
      const boot = await (await fetch('/api/bootstrap', { cache: 'no-store' })).json();
      token = boot.token;
      document.title = boot.title;   // the window host mirrors this into the window title
      document.getElementById('app-title').textContent = boot.title;
      connect();
      resolveReady(boot);
    } catch (e) { toast('Could not reach the app server: ' + e.message); }
  });

  document.getElementById('quit').addEventListener('click', async () => {
    try { await request('POST', '/api/quit'); } catch (e) { /* already gone */ }
    document.body.replaceChildren(el('p', 'empty', 'Stopped. You can close this window.'));
    window.close();
  });

  return { on, el, toast, ready, api: (path, body) => request('POST', path, body), get: path => request('GET', path) };
})();
