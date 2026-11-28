// Chat screen: renders chat_* events (so a reload replays the conversation) and posts messages.
// Text is shown as plain text (pre-wrap); add a Markdown renderer here if you want formatting.
'use strict';
(() => {
  const { el } = nw;
  const log = document.getElementById('chat-log');
  const input = document.getElementById('chat-input');
  const form = document.getElementById('composer');
  const picker = document.getElementById('chat-engine');
  const send = document.getElementById('chat-send'), stop = document.getElementById('chat-stop'), clear = document.getElementById('chat-clear');
  const status = document.getElementById('chat-status');
  const KEY = 'nw.chatEngine';
  let reply = null;      // the assistant bubble the chat_text deltas append to
  let busy = false;

  function scroll() { log.scrollTop = log.scrollHeight; }
  function add(node) { document.getElementById('chat-empty')?.remove(); log.append(node); scroll(); return node; }
  function setBusy(b) {
    busy = b; send.disabled = b; stop.hidden = !b; clear.disabled = b;
    if (!b) input.focus();
  }

  // ---- engine picker ----------------------------------------------------------------------------------------
  nw.ai.onChange(ai => {
    let chosen = picker.value;
    if (!picker.options.length) { try { chosen = localStorage.getItem(KEY) || ''; } catch (e) { chosen = ''; } }
    picker.replaceChildren();
    const def = ai.engines.find(e => e.engine === ai.engine);
    const auto = el('option', '', 'Default' + (def ? ' (' + def.label + ')' : ' (none available)')); auto.value = '';
    picker.append(auto);
    ai.engines.forEach(e => {
      const o = el('option', '', e.label + (e.available ? '' : ' - ' + e.status_label));
      o.value = e.engine; o.disabled = !e.available; picker.append(o);
    });
    picker.value = [...picker.options].some(o => o.value === chosen && !o.disabled) ? chosen : '';
    if (ai.busy) setBusy(true);
  });
  picker.addEventListener('change', () => { try { localStorage.setItem(KEY, picker.value); } catch (e) { /* ok */ } });

  // ---- events ---------------------------------------------------------------------------------------------
  nw.on('chat_user', d => {
    add(el('div', 'msg user', d.text));
    reply = add(el('div', 'msg assistant pending'));
    reply.append(el('span', 'who', d.label));
    reply.body = reply.appendChild(el('div', 'body'));
    status.textContent = d.label + ' is writing...';
    setBusy(true);
  });
  nw.on('chat_text', d => {
    if (!reply) return;
    reply.classList.remove('pending');
    reply.body.append(d.text);   // append, never textContent += (see jobs.js)
    scroll();
  });
  nw.on('chat_done', d => {
    if (reply) {
      reply.classList.remove('pending');
      if (d.status === 'error') { reply.classList.add('error'); reply.body.append((reply.body.textContent ? '\n\n' : '') + d.error); }
      if (d.status === 'cancelled') reply.append(el('div', 'meta', 'stopped'));
      if (d.status === 'ok') {
        const u = d.usage || {}, parts = [d.model];
        if (u.input_tokens != null) parts.push(u.input_tokens + ' in / ' + u.output_tokens + ' out tokens');
        if (u.cost_usd != null) parts.push('$' + Number(u.cost_usd).toFixed(4));
        reply.append(el('div', 'meta', parts.filter(Boolean).join(' - ')));
      }
    }
    reply = null; status.textContent = ''; setBusy(false);
  });
  nw.on('chat_cleared', () => {
    log.replaceChildren(el('p', 'empty', 'Conversation cleared.')); log.firstChild.id = 'chat-empty';
    reply = null;
  });

  // ---- actions --------------------------------------------------------------------------------------------
  form.addEventListener('submit', async ev => {
    ev.preventDefault();
    const text = input.value.trim();
    if (!text || busy) return;
    setBusy(true);
    try { await nw.api('/api/chat', { text, engine: picker.value }); input.value = ''; }
    catch (e) { nw.toast(e.message); setBusy(false); }
  });
  input.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); form.requestSubmit(); } });
  stop.addEventListener('click', () => nw.api('/api/chat/stop').catch(e => nw.toast(e.message)));
  clear.addEventListener('click', () => nw.api('/api/chat/clear').catch(e => nw.toast(e.message)));
})();
