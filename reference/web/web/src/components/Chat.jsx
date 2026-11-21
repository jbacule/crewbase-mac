import React, { useEffect, useRef, useState } from 'react';
import { api, onEvent } from '../api.js';
import { Icon, Markdown, timeAgo } from '../ui.jsx';

function Steps({ steps, live }) {
  const [open, setOpen] = useState(false);
  if (!steps?.length) return null;
  return (
    <div className="steps">
      <button className="steps-toggle" onClick={() => setOpen(!open)}>
        <Icon name="chevron" size={13} className={open ? 'rot90' : ''} />
        {steps.length} {steps.length === 1 ? 'step' : 'steps'}{live ? ' · working' : ''}
      </button>
      {open && (
        <ul className="steps-list">
          {steps.map((s, i) => <li key={i}><span className="step-name">{s.name}</span> <span className="muted">{s.detail}</span></li>)}
        </ul>
      )}
    </div>
  );
}

export default function Chat({ agent, threadId, busy, onThreadCreated }) {
  const [messages, setMessages] = useState([]);
  const [text, setText] = useState('');
  const [files, setFiles] = useState([]);
  const [sending, setSending] = useState(false);
  const [error, setError] = useState('');
  const endRef = useRef(null);
  const fileRef = useRef(null);
  const taRef = useRef(null);

  const load = async () => {
    if (!threadId) { setMessages([]); return; }
    const r = await api(`/threads/${threadId}`);
    setMessages(r.messages);
  };
  useEffect(() => { load(); setError(''); }, [threadId]);

  useEffect(() => onEvent(e => {
    if (e.threadId !== threadId) return;
    if (e.type === 'delta') {
      setMessages(ms => ms.some(m => m.id === e.messageId)
        ? ms.map(m => m.id === e.messageId ? { ...m, content: m.content + e.text } : m)
        : [...ms, { id: e.messageId, role: 'assistant', content: e.text, meta: { streaming: true, steps: [] }, created_at: Date.now() }]);
    } else if (e.type === 'step') {
      setMessages(ms => ms.some(m => m.id === e.messageId)
        ? ms.map(m => m.id === e.messageId ? { ...m, meta: { ...m.meta, steps: [...(m.meta.steps || []), e.step] } } : m)
        : [...ms, { id: e.messageId, role: 'assistant', content: '', meta: { streaming: true, steps: [e.step] }, created_at: Date.now() }]);
    } else if (e.type === 'thread_status') {
      if (e.status === 'running' || e.status !== 'queued') load();
    }
  }), [threadId]);

  useEffect(() => { endRef.current?.scrollIntoView({ block: 'end' }); }, [messages.length, messages[messages.length - 1]?.content?.length]);

  async function send() {
    const t = text.trim();
    if (!t || sending) return;
    setSending(true);
    setError('');
    try {
      let tid = threadId;
      if (!tid) { tid = (await api(`/agents/${agent.id}/threads`, { body: {} })).id; onThreadCreated(tid); }
      let attachments = [];
      if (files.length) {
        const fd = new FormData();
        files.forEach(f => fd.append('files', f));
        attachments = (await api(`/agents/${agent.id}/upload`, { body: fd })).files;
      }
      setMessages(ms => [...ms, { id: `tmp-${Date.now()}`, role: 'user', content: t, meta: { attachments }, created_at: Date.now() }]);
      setText('');
      setFiles([]);
      await api(`/threads/${tid}/messages`, { body: { text: t, attachments } });
    } catch (e) { setError(e.message); }
    setSending(false);
    taRef.current?.focus();
  }

  const stop = () => api(`/threads/${threadId}/stop`, { body: {} });

  return (
    <div className="chat">
      <div className="chat-scroll">
        <div className="chat-inner">
          {!messages.length && (
            <div className="chat-hello">
              <div className="hello-avatar" style={{ background: `${agent.color}22`, borderColor: `${agent.color}55` }}>{agent.avatar}</div>
              <h2>{agent.name}</h2>
              <p className="muted">{agent.title || agent.description || 'Ask anything, or hand off a job.'}</p>
            </div>
          )}
          {messages.map(m => (
            <div key={m.id} className={`msg ${m.role}`}>
              {m.role === 'user' ? (
                <div className="bubble user-bubble">
                  {m.content}
                  {m.meta?.attachments?.length > 0 && <div className="attach-list">{m.meta.attachments.map(a => <span key={a} className="chip"><Icon name="file" size={12} /> {a.split('/').pop().replace(/^\d+-/, '')}</span>)}</div>}
                </div>
              ) : (
                <div className="agent-msg">
                  {m.content ? <div className="bubble agent-bubble"><Markdown text={m.content} /></div>
                    : m.meta?.streaming ? <div className="bubble agent-bubble typing"><span /><span /><span /></div> : null}
                  {m.meta?.error && <div className="msg-error">{m.meta.error}</div>}
                  <div className="msg-foot">
                    <Steps steps={m.meta?.steps} live={m.meta?.streaming} />
                    {!m.meta?.streaming && <span className="muted small">{timeAgo(m.created_at)}{m.meta?.durationMs ? ` · ${Math.round(m.meta.durationMs / 1000)}s` : ''}{m.meta?.model ? ` · ${m.meta.model}` : ''}</span>}
                  </div>
                </div>
              )}
            </div>
          ))}
          <div ref={endRef} />
        </div>
      </div>
      <div className="composer-wrap">
        {error && <div className="banner error">{error}</div>}
        {files.length > 0 && <div className="attach-list pending">{files.map((f, i) => <span key={i} className="chip">{f.name}<button onClick={() => setFiles(files.filter((_, j) => j !== i))} aria-label="Remove"><Icon name="close" size={11} /></button></span>)}</div>}
        <div className="composer">
          <button className="icon-btn" onClick={() => fileRef.current.click()} title="Attach files" aria-label="Attach files"><Icon name="paperclip" /></button>
          <input ref={fileRef} type="file" multiple hidden onChange={e => { setFiles([...files, ...e.target.files]); e.target.value = ''; }} />
          <textarea ref={taRef} rows={1} value={text} placeholder={`Message ${agent.name}`}
            onChange={e => { setText(e.target.value); e.target.style.height = 'auto'; e.target.style.height = `${Math.min(e.target.scrollHeight, 200)}px`; }}
            onKeyDown={e => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send(); } }} />
          {busy
            ? <button className="send-btn stop" onClick={stop} title="Stop" aria-label="Stop"><Icon name="stop" size={14} /></button>
            : <button className="send-btn" onClick={send} disabled={!text.trim() || sending} title="Send" aria-label="Send"><Icon name="send" size={16} stroke={2.2} /></button>}
        </div>
      </div>
    </div>
  );
}
