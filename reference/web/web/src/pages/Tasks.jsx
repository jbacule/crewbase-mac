import React, { useEffect, useState } from 'react';
import { api, onEvent } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Avatar, Select, timeAgo } from '../ui.jsx';

const GROUPS = [
  { key: 'needs_you', title: 'Needs You', hint: 'Answered and waiting for you to read' },
  { key: 'working', title: 'Working' },
  { key: 'waiting', title: 'Waiting', hint: 'Queued until a thread is free' },
  { key: 'failed', title: 'Failed or Stopped' },
  { key: 'done', title: 'Done' },
];

export default function TasksPage() {
  const { agents, go } = useApp();
  const [tasks, setTasks] = useState([]);
  const [agentId, setAgentId] = useState(agents[0]?.id);
  const [prompt, setPrompt] = useState('');
  const [error, setError] = useState('');

  const load = () => api('/tasks').then(setTasks);
  useEffect(() => { load(); }, []);
  useEffect(() => onEvent(e => { if (e.type === 'task_changed') load(); }), []);

  async function submit() {
    if (!prompt.trim()) return;
    setError('');
    try { await api('/tasks', { body: { agentId, prompt } }); setPrompt(''); } catch (e) { setError(e.message); }
  }
  async function open(t) {
    await api(`/tasks/${t.id}/seen`, { body: {} });
    go('agents', t.agent_id, t.thread_id);
  }

  const groupOf = t => (t.status === 'stopped' ? 'failed' : t.status);

  return (
    <div className="page narrow">
      <div className="hero">
        <h1>Hand off the work.</h1>
        <p className="muted">Agents work on tasks side by side. Each answer waits here for you.</p>
      </div>
      <div className="task-box">
        <Select value={agentId} onChange={setAgentId} options={agents.map(a => ({ value: a.id, label: `${a.avatar} ${a.name}` }))} aria-label="Agent" />
        <input className="task-input" placeholder="What do you want done?" value={prompt} onChange={e => setPrompt(e.target.value)} onKeyDown={e => e.key === 'Enter' && submit()} />
        <button className="send-btn" onClick={submit} disabled={!prompt.trim()} aria-label="Start task"><Icon name="send" size={16} stroke={2.2} /></button>
      </div>
      {error && <div className="banner error">{error}</div>}

      {!tasks.length && <p className="muted center pad">No tasks yet. Type one above; you can keep working while it runs.</p>}
      {GROUPS.map(g => {
        const list = tasks.filter(t => groupOf(t) === g.key);
        if (!list.length) return null;
        return (
          <section key={g.key} className="task-group">
            <h4>{g.title} <span className="count">{list.length}</span></h4>
            {list.map(t => (
              <div key={t.id} className="task-row" onClick={() => open(t)} role="button" tabIndex={0}>
                <span className={`status-dot ${t.status}`} />
                <div className="task-main">
                  <div className="task-prompt">{t.prompt}</div>
                  {t.summary && <div className="task-summary">{t.summary}</div>}
                </div>
                <span className="muted small nowrap">{t.status === 'working' ? 'Working…' : timeAgo(t.updated_at)}</span>
                <Avatar agent={{ avatar: t.avatar, color: t.color }} size={24} />
                <button className="icon-btn" onClick={async e => { e.stopPropagation(); await api(`/tasks/${t.id}`, { method: 'DELETE' }); }} title={t.status === 'working' ? 'Stop and remove' : 'Remove'} aria-label="Remove task"><Icon name="close" size={15} /></button>
              </div>
            ))}
          </section>
        );
      })}
    </div>
  );
}
