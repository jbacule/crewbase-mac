import React, { useEffect, useState } from 'react';
import { api, onEvent } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Mark, Modal, Field, Select, Avatar, Markdown } from '../ui.jsx';

function ConnectApp({ app, onClose, onDone }) {
  const [vals, setVals] = useState({});
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  async function connect() {
    setErr(''); setBusy(true);
    try {
      const r = await api(`/apps/${app.id}/connect`, { body: vals });
      if (r.next) window.open(r.next, '_blank', 'width=520,height=680');
      onDone();
      if (!r.next) onClose();
    } catch (e) { setErr(e.message); }
    setBusy(false);
  }
  return (
    <Modal title={`Connect ${app.name}`} onClose={onClose} footer={<>
      <div className="spacer" /><button className="btn ghost" onClick={onClose}>Cancel</button>
      <button className="btn primary" onClick={connect} disabled={busy}>{busy ? 'Checking…' : app.auth === 'oauth' ? 'Sign In with Google' : 'Connect'}</button>
    </>}>
      <div className="connect-head"><Mark id={app.id} size={40} /><div><b>{app.name}</b><div className="muted small">{app.blurb}</div></div></div>
      <p className="help-text">{app.help}</p>
      {app.redirectUri && <Field label="Redirect URL" hint="Add this exact URL to the OAuth client's authorized redirect URIs."><input className="input mono" readOnly value={app.redirectUri} onFocus={e => e.target.select()} /></Field>}
      {app.fields.map(f => (
        <Field key={f.key} label={f.label}><input className="input mono" type={f.secret ? 'password' : 'text'} placeholder={f.placeholder} autoComplete="off" value={vals[f.key] || ''} onChange={e => setVals({ ...vals, [f.key]: e.target.value })} /></Field>
      ))}
      <p className="muted small">Saved only in Crewbase’s local database on this Mac. Agents get tools for: {app.tools.join(', ')}.</p>
      {err && <div className="banner error">{err}</div>}
    </Modal>
  );
}

function Apps({ apps, reload }) {
  const [connecting, setConnecting] = useState(null);
  const [q, setQ] = useState('');
  const cats = [...new Set(apps.map(a => a.category))];
  const shown = apps.filter(a => !q || a.name.toLowerCase().includes(q.toLowerCase()));
  return (
    <>
      <header className="mk-head"><div><h2>Apps</h2><p className="muted">Connect the tools and services your agents work with.</p></div></header>
      <div className="search wide"><Icon name="search" size={15} /><input placeholder="Search apps" value={q} onChange={e => setQ(e.target.value)} /></div>
      {cats.map(c => {
        const list = shown.filter(a => a.category === c);
        if (!list.length) return null;
        return (
          <section key={c} className="mk-section">
            <h4>{c} <span className="count">{list.length}</span></h4>
            <div className="mk-grid">
              {list.map(a => (
                <div key={a.id} className="mk-item">
                  <Mark id={a.id} size={40} />
                  <div className="mk-text"><div className="mk-title">{a.name}</div><div className="mk-sub">{a.connected ? `Connected · ${a.account}` : a.blurb}</div></div>
                  {a.connected
                    ? <button className="btn ghost sm" onClick={async () => { if (confirm(`Disconnect ${a.name}? Agents lose its tools.`)) { await api(`/apps/${a.id}`, { method: 'DELETE' }); reload(); } }}>Disconnect</button>
                    : <button className="btn sm" onClick={() => setConnecting(a)}>{a.pending ? <><Icon name="refresh" size={13} /> Finish</> : <><Icon name="plus" size={13} /> Connect</>}</button>}
                </div>
              ))}
            </div>
          </section>
        );
      })}
      <p className="muted small">Apps work with Claude agents. ChatGPT, Gemini and OpenCode agents don’t get app tools yet.</p>
      {connecting && <ConnectApp app={connecting} onClose={() => setConnecting(null)} onDone={reload} />}
    </>
  );
}

function Agents() {
  const { go } = useApp();
  const [list, setList] = useState([]);
  const [q, setQ] = useState('');
  useEffect(() => { api('/catalog/agents').then(setList); }, []);
  async function add(a) {
    const created = await api(`/catalog/agents/${a.key}/add`, { body: {} });
    go('agents', created.id, 'new');
  }
  const shown = list.filter(a => !q || `${a.name} ${a.title}`.toLowerCase().includes(q.toLowerCase()));
  const featured = shown.filter(a => a.category === 'Featured');
  const cats = [...new Set(shown.filter(a => a.category !== 'Featured').map(a => a.category))];
  return (
    <>
      <header className="mk-head"><div><h2>Agents</h2><p className="muted">Ready-made agents with their own instructions and skills.</p></div></header>
      <div className="search wide"><Icon name="search" size={15} /><input placeholder="Search agents" value={q} onChange={e => setQ(e.target.value)} /></div>
      {featured.length > 0 && <section className="mk-section"><h4>Featured</h4>
        <div className="feat-grid">{featured.map(a => (
          <div key={a.key} className="feat-card">
            <div className="feat-top"><Avatar agent={a} size={40} /><button className="btn sm" onClick={() => add(a)}><Icon name="plus" size={13} /> Add</button></div>
            <div className="mk-title">{a.name}</div>
            <div className="mk-sub clamp3">{a.title}. {a.instructions}</div>
            <div className="muted small">{a.skills.length} skills · {a.skillNames.join(', ')}</div>
          </div>
        ))}</div></section>}
      {cats.map(c => (
        <section key={c} className="mk-section"><h4>{c}</h4>
          <div className="mk-grid">{shown.filter(a => a.category === c).map(a => (
            <div key={a.key} className="mk-item">
              <Avatar agent={a} size={40} />
              <div className="mk-text"><div className="mk-title">{a.name}</div><div className="mk-sub">{a.title}</div></div>
              <button className="btn sm" onClick={() => add(a)}><Icon name="plus" size={13} /> Add</button>
            </div>
          ))}</div>
        </section>
      ))}
    </>
  );
}

function SkillEditor({ skill, onClose, onSaved }) {
  const [s, setS] = useState(skill || { name: '', description: '', body: '' });
  const [err, setErr] = useState('');
  async function save() {
    setErr('');
    try {
      if (skill?.id) await api(`/skills/${skill.id}`, { method: 'PATCH', body: s });
      else await api('/skills', { body: s });
      onSaved(); onClose();
    } catch (e) { setErr(e.message); }
  }
  return (
    <Modal title={skill?.id ? 'Edit Skill' : 'Create Skill'} onClose={onClose} width={640} footer={<><div className="spacer" /><button className="btn ghost" onClick={onClose}>Cancel</button><button className="btn primary" onClick={save}>{skill?.id ? 'Save Changes' : 'Create Skill'}</button></>}>
      {err && <div className="banner error">{err}</div>}
      <Field label="Name"><input className="input" value={s.name} placeholder="Weekly report" onChange={e => setS({ ...s, name: e.target.value })} /></Field>
      <Field label="Description" hint="When should an agent use this? Agents decide from this line."><input className="input" value={s.description} onChange={e => setS({ ...s, description: e.target.value })} /></Field>
      <Field label="Instructions" hint="Markdown. Steps the agent follows."><textarea className="input mono" rows={12} value={s.body} onChange={e => setS({ ...s, body: e.target.value })} /></Field>
    </Modal>
  );
}

function Skills() {
  const { agents } = useApp();
  const [data, setData] = useState({ installed: [], catalog: [] });
  const [q, setQ] = useState('');
  const [adding, setAdding] = useState(null);
  const [target, setTarget] = useState('');
  const [editing, setEditing] = useState(null);
  const [viewing, setViewing] = useState(null);
  const [msg, setMsg] = useState('');
  const load = () => api('/skills').then(setData);
  useEffect(() => { load(); }, []);

  const isUrl = /github\.com\//.test(q);
  async function importUrl() {
    setMsg('');
    try { const s = await api('/skills/import', { body: { url: q } }); setQ(''); setMsg(`Imported “${s.name}”. Assign it to an agent in the agent's settings.`); load(); } catch (e) { setMsg(e.message); }
  }
  async function install() {
    await api('/skills/install', { body: { slug: adding.slug, agentId: target || undefined } });
    setAdding(null); setTarget(''); load();
  }
  const match = s => !q || isUrl || `${s.name} ${s.description}`.toLowerCase().includes(q.toLowerCase());
  const cats = [...new Set(data.catalog.map(s => s.category))];

  return (
    <>
      <header className="mk-head"><div><h2>Skills</h2><p className="muted">Instructions that teach an agent a task.</p></div><button className="btn" onClick={() => setEditing({})}><Icon name="plus" size={14} /> Create Skill</button></header>
      <div className="search-row">
        <div className="search wide"><Icon name="search" size={15} /><input placeholder="Search, or paste a GitHub link to a SKILL.md" value={q} onChange={e => setQ(e.target.value)} onKeyDown={e => e.key === 'Enter' && isUrl && importUrl()} /></div>
        {isUrl && <button className="btn primary" onClick={importUrl}>Import</button>}
      </div>
      {msg && <div className="banner">{msg}</div>}
      <section className="mk-section"><h4>Your Skills</h4>
        {data.installed.filter(match).length ? <div className="mk-grid">{data.installed.filter(match).map(s => (
          <div key={s.id} className="mk-item clickable" onClick={() => setViewing(s)} role="button" tabIndex={0}>
            <span className="skill-ico"><Icon name="spark" size={18} /></span>
            <div className="mk-text"><div className="mk-title">{s.name}</div><div className="mk-sub">{s.description}</div></div>
            <span className="muted small nowrap">{s.agents} agent{s.agents === 1 ? '' : 's'}</span>
          </div>
        ))}</div> : <div className="empty-inline"><Icon name="spark" /> <div><b>No skills yet.</b><div className="muted small">Add one below, or create your own.</div></div></div>}
      </section>
      {cats.map(c => {
        const list = data.catalog.filter(s => s.category === c && match(s));
        if (!list.length) return null;
        return (
          <section key={c} className="mk-section"><h4>{c}</h4>
            <div className="mk-grid">{list.map(s => (
              <div key={s.slug} className="mk-item">
                <span className="skill-ico"><Icon name="file" size={18} /></span>
                <div className="mk-text"><div className="mk-title">{s.name}</div><div className="mk-sub">{s.description}</div></div>
                <button className="btn sm" onClick={() => setAdding(s)}>{s.installed ? <><Icon name="plus" size={13} /> Assign</> : <><Icon name="plus" size={13} /> Add</>}</button>
              </div>
            ))}</div>
          </section>
        );
      })}
      {adding && (
        <Modal title={`Add ${adding.name}`} onClose={() => setAdding(null)} footer={<><div className="spacer" /><button className="btn ghost" onClick={() => setAdding(null)}>Cancel</button><button className="btn primary" onClick={install}>Add Skill</button></>}>
          <p className="muted">{adding.description}</p>
          <Field label="Give It to an Agent"><Select value={target} onChange={setTarget} options={[{ value: '', label: 'Just add to my skills' }, ...agents.map(a => ({ value: a.id, label: `${a.avatar} ${a.name}` }))]} /></Field>
          <details><summary className="muted small">Show instructions</summary><Markdown text={adding.body} /></details>
        </Modal>
      )}
      {viewing && (
        <Modal title={viewing.name} onClose={() => setViewing(null)} width={680} footer={<>
          <button className="btn danger ghost" onClick={async () => { if (confirm(`Delete ${viewing.name}? Agents that use it lose it.`)) { await api(`/skills/${viewing.id}`, { method: 'DELETE' }); setViewing(null); load(); } }}>Delete</button>
          <div className="spacer" /><button className="btn" onClick={() => { setEditing(viewing); setViewing(null); }}>Edit</button></>}>
          <p className="muted">{viewing.description}</p><Markdown text={viewing.body} />
        </Modal>
      )}
      {editing && <SkillEditor skill={editing.id ? editing : null} onClose={() => setEditing(null)} onSaved={load} />}
    </>
  );
}

export default function MarketplacePage() {
  const { route, go } = useApp();
  const tab = route.args[0] || 'apps';
  const [apps, setApps] = useState([]);
  const loadApps = () => api('/apps').then(setApps);
  useEffect(() => { loadApps(); }, []);
  useEffect(() => onEvent(e => { if (e.type === 'apps_changed') loadApps(); }), []);
  const mine = apps.filter(a => a.connected || a.pending);
  return (
    <div className="split">
      <aside className="list-pane">
        <div className="pane-title">Marketplace</div>
        <div className="list-scroll">
          <button className={`nav-item ${tab === 'apps' ? 'active' : ''}`} onClick={() => go('marketplace', 'apps')}><Icon name="grid" size={16} /> Apps</button>
          <button className={`nav-item ${tab === 'agents' ? 'active' : ''}`} onClick={() => go('marketplace', 'agents')}><Icon name="agents" size={16} /> Agents</button>
          <button className={`nav-item ${tab === 'skills' ? 'active' : ''}`} onClick={() => go('marketplace', 'skills')}><Icon name="spark" size={16} /> Skills</button>
          {mine.length > 0 && <div className="nav-label">Your Apps</div>}
          {mine.map(a => <div key={a.id} className="nav-item static"><Mark id={a.id} size={18} /> {a.name}{a.pending && <span className="warn-dot" title="Sign-in not finished">!</span>}</div>)}
        </div>
      </aside>
      <section className="page">
        {tab === 'apps' && <Apps apps={apps} reload={loadApps} />}
        {tab === 'agents' && <Agents />}
        {tab === 'skills' && <Skills />}
      </section>
    </div>
  );
}
