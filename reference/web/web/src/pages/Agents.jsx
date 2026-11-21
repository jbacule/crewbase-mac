import React, { useEffect, useMemo, useState } from 'react';
import { api, onEvent } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Avatar, Mark, timeAgo } from '../ui.jsx';
import Chat from '../components/Chat.jsx';
import AgentSettings from '../components/AgentSettings.jsx';

export default function AgentsPage() {
  const { agents, providers, busy, route, go } = useApp();
  const [agentId, threadParam] = route.args;
  const agent = agents.find(a => a.id === agentId) || agents[0];
  const [threads, setThreads] = useState([]);
  const [lastByAgent, setLastByAgent] = useState({});
  const [query, setQuery] = useState('');
  const [results, setResults] = useState(null);
  const [panel, setPanel] = useState(false);
  const [showThreads, setShowThreads] = useState(false);

  const loadThreads = async () => {
    if (!agent) return;
    const t = await api(`/agents/${agent.id}/threads`);
    setThreads(t);
  };
  const loadLast = async () => {
    const entries = await Promise.all(agents.map(async a => [a.id, (await api(`/agents/${a.id}/threads`))[0]]));
    setLastByAgent(Object.fromEntries(entries));
  };
  useEffect(() => { loadThreads(); }, [agent?.id]);
  useEffect(() => { loadLast(); }, [agents.length]);
  useEffect(() => onEvent(e => {
    if (e.type === 'thread_status' && e.status !== 'running' && e.status !== 'queued') { loadThreads(); loadLast(); }
  }), [agent?.id, agents.length]);
  useEffect(() => {
    if (!query.trim()) { setResults(null); return; }
    const t = setTimeout(() => api(`/search?q=${encodeURIComponent(query)}`).then(setResults), 200);
    return () => clearTimeout(t);
  }, [query]);

  const threadId = threadParam === 'new' ? null : (threadParam || threads.find(t => t.source === 'chat')?.id || threads[0]?.id || null);
  const thread = threads.find(t => t.id === threadId);
  const prov = providers.find(p => p.id === agent?.provider);
  const modelName = prov?.models.find(m => m.id === agent?.model)?.name || agent?.model;

  async function newAgent() {
    const a = await api('/agents', { body: { name: 'New agent' } });
    go('agents', a.id, 'new');
    setPanel(true);
  }

  const sorted = useMemo(() => [...agents].sort((a, b) => (lastByAgent[b.id]?.updated_at || b.created_at) - (lastByAgent[a.id]?.updated_at || a.created_at)), [agents, lastByAgent]);

  if (!agent) return null;
  return (
    <div className="split">
      <aside className="list-pane">
        <div className="list-head">
          <div className="search"><Icon name="search" size={15} /><input placeholder="Search chats" value={query} onChange={e => setQuery(e.target.value)} /></div>
          <button className="icon-btn" onClick={newAgent} title="New agent" aria-label="New agent"><Icon name="plus" /></button>
        </div>
        <div className="list-scroll">
          {results ? (
            results.length ? results.map(r => {
              const a = agents.find(x => x.id === r.agent_id);
              return (
                <button key={r.id} className="list-item" onClick={() => { setQuery(''); go('agents', r.agent_id, r.id); }}>
                  <Avatar agent={a} size={34} />
                  <div className="li-text"><div className="li-title">{r.title}</div><div className="li-sub">{a?.name}</div></div>
                </button>
              );
            }) : <div className="muted pad">No chats match.</div>
          ) : sorted.map(a => {
            const last = lastByAgent[a.id];
            const running = busy.some(t => last?.id === t);
            return (
              <button key={a.id} className={`list-item ${a.id === agent.id ? 'active' : ''}`} onClick={() => go('agents', a.id)}>
                <Avatar agent={a} size={38} />
                <div className="li-text">
                  <div className="li-row"><span className="li-title">{a.name}</span><span className="li-time">{timeAgo(last?.updated_at)}</span></div>
                  <div className="li-sub">{running ? <span className="live-dot">Working…</span> : (last?.last || a.title || a.description || 'No chats yet').replace(/[#*`]/g, '').slice(0, 80)}</div>
                </div>
              </button>
            );
          })}
        </div>
      </aside>

      <section className="chat-pane">
        <header className="chat-head">
          <button className="agent-chip" onClick={() => setPanel(!panel)} title="Agent settings">
            <Avatar agent={agent} size={24} /><span>{agent.name}</span>
          </button>
          <div className="thread-picker">
            <button className="ghost-btn" onClick={() => setShowThreads(!showThreads)}>
              {thread?.title || 'New chat'} <Icon name="chevron" size={13} className="rot90" />
            </button>
            {showThreads && (
              <div className="menu" onMouseLeave={() => setShowThreads(false)}>
                <button className="menu-item" onClick={() => { setShowThreads(false); go('agents', agent.id, 'new'); }}><Icon name="plus" size={14} /> New chat</button>
                <div className="menu-sep" />
                {threads.map(t => (
                  <button key={t.id} className={`menu-item ${t.id === threadId ? 'sel' : ''}`} onClick={() => { setShowThreads(false); go('agents', agent.id, t.id); }}>
                    <span className="ellipsis">{t.source !== 'chat' && <span className="tag">{t.source}</span>} {t.title}</span>
                    <span className="muted small">{timeAgo(t.updated_at)}</span>
                  </button>
                ))}
              </div>
            )}
          </div>
          <div className="spacer" />
          <span className="model-chip"><Mark id={agent.provider} size={16} /> {modelName}{agent.effort ? ` · ${agent.effort}` : ''}</span>
          <button className="icon-btn" onClick={() => go('agents', agent.id, 'new')} title="New chat" aria-label="New chat"><Icon name="plus" /></button>
          <button className={`icon-btn ${panel ? 'on' : ''}`} onClick={() => setPanel(!panel)} title="Agent settings" aria-label="Agent settings"><Icon name="sliders" /></button>
        </header>
        <Chat key={`${agent.id}-${threadId || 'new'}`} agent={agent} threadId={threadId} busy={!!threadId && busy.includes(threadId)}
          onThreadCreated={id => { go('agents', agent.id, id); loadThreads(); }} />
      </section>

      {panel && <AgentSettings agent={agent} onClose={() => setPanel(false)} />}
    </div>
  );
}
