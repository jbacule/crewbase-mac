import React, { useEffect, useState } from 'react';
import { api } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Field, Select, Avatar, Mark } from '../ui.jsx';

const COLORS = ['#2dd4bf', '#60a5fa', '#a78bfa', '#f472b6', '#fb923c', '#fbbf24', '#34d399', '#f87171'];
const EMOJI = ['🤖', '🔭', '🧪', '🗺️', '☀️', '🚀', '💬', '✏️', '🦉', '🐙', '🧠', '📚', '🛠️', '📈', '🎯', '🌱'];

export default function AgentSettings({ agent, onClose }) {
  const { providers, go, refresh } = useApp();
  const [draft, setDraft] = useState(agent);
  const [view, setView] = useState('main');
  const [memories, setMemories] = useState([]);
  const [skills, setSkills] = useState({ installed: [] });
  const [assigned, setAssigned] = useState([]);
  const [newMem, setNewMem] = useState('');
  const [saved, setSaved] = useState(false);

  useEffect(() => { setDraft(agent); }, [agent.id, agent.updated_at]);
  const loadExtras = () => {
    api(`/agents/${agent.id}/memories`).then(setMemories);
    api('/skills').then(setSkills);
    api(`/agents/${agent.id}/skills`).then(setAssigned);
  };
  useEffect(loadExtras, [agent.id]);

  const prov = providers.find(p => p.id === draft.provider);
  const set = (k, v) => setDraft(d => ({ ...d, [k]: v }));

  async function save(fields) {
    const body = fields || {
      name: draft.name, title: draft.title, description: draft.description, avatar: draft.avatar, color: draft.color,
      provider: draft.provider, model: draft.model, effort: draft.effort, instructions: draft.instructions, permission: draft.permission,
    };
    await api(`/agents/${agent.id}`, { method: 'PATCH', body });
    await refresh();
    setSaved(true);
    setTimeout(() => setSaved(false), 1200);
  }
  const dirty = ['name', 'title', 'description', 'avatar', 'color', 'provider', 'model', 'effort', 'instructions', 'permission'].some(k => (draft[k] ?? '') !== (agent[k] ?? ''));

  async function toggleSkill(id) {
    const next = assigned.includes(id) ? assigned.filter(x => x !== id) : [...assigned, id];
    setAssigned(next);
    await api(`/agents/${agent.id}/skills`, { method: 'PUT', body: { skillIds: next } });
  }
  async function addMemory() {
    if (!newMem.trim()) return;
    await api(`/agents/${agent.id}/memories`, { body: { text: newMem.trim() } });
    setNewMem('');
    loadExtras();
  }
  async function remove() {
    if (!confirm(`Delete ${agent.name}? Its chats, memories, routines and workspace files are deleted too. This can’t be undone.`)) return;
    await api(`/agents/${agent.id}`, { method: 'DELETE' });
    onClose();
    go('agents');
  }

  const header = (title, back) => (
    <div className="panel-head">
      {back ? <button className="icon-btn" onClick={() => setView('main')} aria-label="Back"><Icon name="back" /></button> : <Icon name="sliders" />}
      <h3>{title}</h3>
      <div className="spacer" />
      <button className="icon-btn" onClick={onClose} aria-label="Close"><Icon name="close" /></button>
    </div>
  );

  if (view === 'memories') return (
    <aside className="side-panel">
      {header('Memories', true)}
      <div className="panel-body">
        <p className="muted small">Facts {agent.name} keeps between chats. Claude agents save these on their own when you share a lasting preference; every provider reads them.</p>
        <div className="inline-form"><input className="input" placeholder="Add a memory" value={newMem} onChange={e => setNewMem(e.target.value)} onKeyDown={e => e.key === 'Enter' && addMemory()} /><button className="btn" onClick={addMemory}>Add</button></div>
        {memories.length ? memories.map(m => (
          <div key={m.id} className="mem-row"><span>{m.text}</span><button className="icon-btn" onClick={async () => { await api(`/memories/${m.id}`, { method: 'DELETE' }); loadExtras(); }} aria-label="Forget"><Icon name="trash" size={15} /></button></div>
        )) : <div className="muted pad">No memories yet.</div>}
      </div>
    </aside>
  );

  if (view === 'skills') return (
    <aside className="side-panel">
      {header('Skills', true)}
      <div className="panel-body">
        <p className="muted small">Skills teach {agent.name} one task each. Add more from the Marketplace.</p>
        {skills.installed.length ? skills.installed.map(s => (
          <label key={s.id} className="check-row">
            <input type="checkbox" checked={assigned.includes(s.id)} onChange={() => toggleSkill(s.id)} />
            <div><div className="row-title">{s.name}</div><div className="row-sub">{s.description}</div></div>
          </label>
        )) : <div className="muted pad">No skills installed yet.</div>}
        <button className="btn ghost full" onClick={() => go('marketplace', 'skills')}><Icon name="market" size={15} /> Browse Skills</button>
      </div>
    </aside>
  );

  return (
    <aside className="side-panel">
      {header('Agent Settings')}
      <div className="panel-body">
        <div className="avatar-edit">
          <Avatar agent={draft} size={64} />
          <div className="emoji-grid">{EMOJI.map(e => <button key={e} className={draft.avatar === e ? 'sel' : ''} onClick={() => set('avatar', e)}>{e}</button>)}</div>
          <div className="color-row">{COLORS.map(c => <button key={c} className={`swatch ${draft.color === c ? 'sel' : ''}`} style={{ background: c }} onClick={() => set('color', c)} aria-label={`Color ${c}`} />)}</div>
        </div>
        <Field label="Name"><input className="input" value={draft.name} onChange={e => set('name', e.target.value)} /></Field>
        <Field label="Title"><input className="input" value={draft.title || ''} placeholder="Describe what your agent does" onChange={e => set('title', e.target.value)} /></Field>
        <Field label="Description"><textarea className="input" rows={2} value={draft.description || ''} onChange={e => set('description', e.target.value)} /></Field>

        <div className="section-label">Brain</div>
        <Field label="Provider">
          <div className="provider-pick">
            {providers.filter(p => p.installed).map(p => (
              <button key={p.id} className={`prov-opt ${draft.provider === p.id ? 'sel' : ''}`}
                onClick={() => setDraft(d => ({ ...d, provider: p.id, model: p.defaultModel, effort: p.efforts.length ? 'medium' : null }))}>
                <Mark id={p.id} size={18} /> {p.name}
              </button>
            ))}
          </div>
        </Field>
        <div className="two-col">
          <Field label="Model"><Select value={draft.model} onChange={v => set('model', v)} options={(prov?.models || []).filter(m => !prov.hiddenModels?.includes(m.id)).map(m => ({ value: m.id, label: m.name }))} /></Field>
          {prov?.efforts.length > 0 && <Field label="Effort"><Select value={draft.effort || 'medium'} onChange={v => set('effort', v)} options={prov.efforts} /></Field>}
        </div>
        {prov && !prov.apps && <p className="muted small">{prov.name} agents can’t use connected apps or the memory tool yet; they still read saved memories and skills.</p>}

        <div className="section-label">Knows</div>
        <Field label="Instructions" hint="Added to every chat with this agent.">
          <textarea className="input" rows={5} value={draft.instructions || ''} placeholder="How should this agent work? What should it always or never do?" onChange={e => set('instructions', e.target.value)} />
        </Field>
        <div className="card-list">
          <button className="card-row" onClick={() => setView('memories')}><Icon name="brain" size={16} /> Memories <span className="muted">{memories.length} saved</span><Icon name="chevron" size={14} /></button>
          <button className="card-row" onClick={() => setView('skills')}><Icon name="spark" size={16} /> Skills <span className="muted">{assigned.length} assigned</span><Icon name="chevron" size={14} /></button>
          <button className="card-row" onClick={() => go('library', agent.id)}><Icon name="library" size={16} /> Files <span className="muted">Library</span><Icon name="chevron" size={14} /></button>
          <button className="card-row" onClick={() => go('schedule')}><Icon name="schedule" size={16} /> Routines <span className="muted">Schedule</span><Icon name="chevron" size={14} /></button>
        </div>

        <div className="section-label">Rules</div>
        <Field label="Permissions" hint={draft.permission === 'full' ? 'Can run shell commands and edit any file without asking. Use with care.' : 'Can read, search the web, write files in its workspace and use connected apps. No shell commands.'}>
          <Select value={draft.permission} onChange={v => set('permission', v)} options={[{ value: 'standard', label: 'Standard' }, { value: 'full', label: 'Full access' }]} />
        </Field>

        <div className="panel-actions">
          <button className="btn danger ghost" onClick={remove}><Icon name="trash" size={15} /> Delete Agent</button>
          <div className="spacer" />
          <button className="btn primary" disabled={!dirty} onClick={() => save()}>{saved ? 'Saved' : 'Save Changes'}</button>
        </div>
      </div>
    </aside>
  );
}
