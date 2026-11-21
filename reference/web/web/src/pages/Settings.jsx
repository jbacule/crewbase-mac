import React, { useEffect, useState } from 'react';
import { api } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Mark, Toggle, Select, Field, Row, Modal } from '../ui.jsx';

const SECTIONS = [
  { id: 'general', label: 'General', icon: 'settings' },
  { id: 'providers', label: 'Providers', icon: 'spark' },
  { id: 'defaults', label: 'Agent Defaults', icon: 'agents' },
  { id: 'memory', label: 'Memory', icon: 'brain' },
  { id: 'vault', label: 'Vault', icon: 'key' },
];

function ProviderDetail({ id, back }) {
  const { refresh } = useApp();
  const [p, setP] = useState(null);
  const [keyModal, setKeyModal] = useState(false);
  const [key, setKey] = useState('');
  const [test, setTest] = useState(null);
  const load = () => api('/providers').then(list => setP(list.find(x => x.id === id)));
  useEffect(() => { load(); }, [id]);
  if (!p) return null;
  const save = async body => { await api(`/providers/${id}`, { method: 'PATCH', body }); await load(); refresh(); };
  const toggleModel = m => save({ hiddenModels: p.hiddenModels.includes(m) ? p.hiddenModels.filter(x => x !== m) : [...p.hiddenModels, m] });

  async function runTest() {
    setTest({ busy: true });
    try { setTest(await api(`/providers/${id}/test`, { body: {} })); } catch (e) { setTest({ ok: false, error: e.message }); }
  }

  return (
    <div className="settings-body">
      <div className="crumbs"><button className="link" onClick={back}>Providers</button> <Icon name="chevron" size={12} /> {p.name}</div>
      <div className="prov-hero">
        <Mark id={p.id} size={44} />
        <div><h2>{p.name} {p.installed ? <span className="pill ok">Installed</span> : <span className="pill">Not installed</span>}</h2>
          <div className="muted small">{p.agentsUsing} agent{p.agentsUsing === 1 ? '' : 's'} use it · runs through the {p.runtime}</div></div>
      </div>

      <h4 className="sub-head">Sign-In</h4>
      <div className="card-box">
        <Row title="Your CLI Sign-In" sub={`Crewbase runs ${p.bin} with the account you signed into on this Mac. ${p.signIn}`}>
          <button className="btn sm" onClick={runTest} disabled={!p.installed || test?.busy}>{test?.busy ? 'Testing…' : 'Test Connection'}</button>
        </Row>
        {test && !test.busy && <div className={`banner ${test.ok ? 'ok' : 'error'}`}>{test.ok ? `Working. Reply: “${test.reply}”` : `Failed: ${test.error || test.reply}`}</div>}
        {p.apiKeyEnv && (
          <Row title="API Key" sub={p.hasApiKey ? `A key is saved. Runs bill to that key instead of your sign-in.` : `No key. Optional: runs then bill per request to the key (${p.apiKeyEnv}).`}>
            {p.hasApiKey ? <button className="btn ghost sm" onClick={() => save({ apiKey: '' })}>Remove Key</button> : <button className="btn sm" onClick={() => setKeyModal(true)}>Add Key</button>}
          </Row>
        )}
      </div>

      <h4 className="sub-head">Runtime</h4>
      <div className="card-box">
        <Row title="Version" sub={p.installed ? `${p.version || 'unknown'} · ${p.path}` : `Install the ${p.runtime} to use ${p.name}.`} />
        {p.id === 'claude' && (
          <Row title="Use My Claude Code Setup" sub="On: agents also load your ~/.claude CLAUDE.md, skills, plugins, hooks and MCP servers. Off: each turn sends a shorter prompt; workspace skills still load.">
            <Toggle checked={p.useMySetup} onChange={v => save({ useMySetup: v })} label="Use my setup" />
          </Row>
        )}
      </div>

      <h4 className="sub-head">Models</h4>
      <div className="card-box">
        <Row title="Default Model" sub="New agents on this provider start with it.">
          <Select value={p.defaultModel} onChange={v => save({ defaultModel: v })} options={p.models.map(m => ({ value: m.id, label: m.name }))} />
        </Row>
        <div className="muted small pad-x">{p.models.length - p.hiddenModels.length} of {p.models.length} models show in the model picker.</div>
        {p.models.map(m => (
          <Row key={m.id} title={<>{m.name} <code className="muted">{m.id}</code></>}><Toggle checked={!p.hiddenModels.includes(m.id)} onChange={() => toggleModel(m.id)} label={m.name} /></Row>
        ))}
      </div>

      {keyModal && (
        <Modal title={`${p.name} API Key`} onClose={() => setKeyModal(false)} footer={<><div className="spacer" /><button className="btn ghost" onClick={() => setKeyModal(false)}>Cancel</button><button className="btn primary" disabled={!key.trim()} onClick={async () => { await save({ apiKey: key.trim() }); setKey(''); setKeyModal(false); }}>Save Key</button></>}>
          <Field label="API Key" hint="Stored in Crewbase’s local database (owner-only file permissions). Passed to the CLI as an environment variable."><input className="input mono" type="password" autoComplete="off" value={key} onChange={e => setKey(e.target.value)} /></Field>
        </Modal>
      )}
    </div>
  );
}

function Providers({ open }) {
  const { settings, refresh } = useApp();
  const [list, setList] = useState([]);
  const [busy, setBusy] = useState(false);
  const load = async (r) => { setBusy(true); setList(await api(`/providers${r ? '?refresh=1' : ''}`)); setBusy(false); };
  useEffect(() => { load(); }, []);
  const installed = list.filter(p => p.installed);
  const missing = list.filter(p => !p.installed);
  return (
    <div className="settings-body">
      <h2>Providers</h2>
      <div className="card-box">
        <Row title="Default Provider" sub="New agents start with this provider.">
          <Select value={settings.defaultProvider} onChange={async v => { await api('/settings', { method: 'PATCH', body: { defaultProvider: v } }); refresh(); }} options={installed.map(p => ({ value: p.id, label: p.name }))} />
        </Row>
      </div>
      <div className="sub-head-row"><h4 className="sub-head">On This Mac</h4><button className="btn ghost sm" onClick={() => load(true)} disabled={busy}><Icon name="refresh" size={13} /> {busy ? 'Checking…' : 'Check Again'}</button></div>
      <div className="card-box">
        {installed.map(p => (
          <Row key={p.id} onClick={() => open(p.id)} title={<span className="row-with-mark"><Mark id={p.id} size={24} /> {p.name}</span>} sub={`${p.runtime} ${p.version ? `· ${p.version}` : ''}${p.hasApiKey ? ' · API key' : ' · your sign-in'} · ${p.agentsUsing} agent${p.agentsUsing === 1 ? '' : 's'}`}>
            <Icon name="chevron" size={15} />
          </Row>
        ))}
        {!installed.length && <div className="muted pad">No agent CLIs found. Install Claude Code or Codex, then Check Again.</div>}
      </div>
      {missing.length > 0 && <>
        <h4 className="sub-head">Other Providers</h4>
        <div className="card-box">{missing.map(p => <Row key={p.id} title={<span className="row-with-mark"><Mark id={p.id} size={24} /> {p.name}</span>} sub={`Not installed. Install the ${p.runtime} and sign in.`} />)}</div>
      </>}
      <p className="muted small">Claude streams live and supports apps, the memory tool and native skills. ChatGPT runs through Codex with resumable chats. Gemini and OpenCode run in plain-text mode: each turn sends recent history.</p>
    </div>
  );
}

function Vault() {
  const [items, setItems] = useState([]);
  const [form, setForm] = useState(null);
  const load = () => api('/vault').then(setItems);
  useEffect(() => { load(); }, []);
  const envName = n => `CREWBASE_SECRET_${n.toUpperCase().replace(/[^A-Z0-9]+/g, '_')}`;
  return (
    <div className="settings-body">
      <div className="sub-head-row"><h2>Vault</h2><button className="btn primary sm" onClick={() => setForm({ name: '', kind: 'api_key', value: '' })}><Icon name="plus" size={13} /> New Item</button></div>
      <p className="muted">Secrets agents can use without seeing them in chat. Each one is passed to every agent run as an environment variable, so scripts and tools can read it.</p>
      <div className="card-box">
        {items.map(i => (
          <Row key={i.id} title={i.name} sub={<><span className="tag">{i.kind.replace('_', ' ')}</span> <code>${envName(i.name)}</code></>}>
            <button className="icon-btn" onClick={async () => { if (confirm(`Delete ${i.name}?`)) { await api(`/vault/${i.id}`, { method: 'DELETE' }); load(); } }} aria-label="Delete"><Icon name="trash" size={15} /></button>
          </Row>
        ))}
        {!items.length && <div className="muted pad">Nothing saved yet.</div>}
      </div>
      {form && (
        <Modal title="New Vault Item" onClose={() => setForm(null)} footer={<><div className="spacer" /><button className="btn ghost" onClick={() => setForm(null)}>Cancel</button><button className="btn primary" onClick={async () => { await api('/vault', { body: form }); setForm(null); load(); }}>Save</button></>}>
          <div className="two-col">
            <Field label="Name"><input className="input" value={form.name} placeholder="stripe_test" onChange={e => setForm({ ...form, name: e.target.value })} /></Field>
            <Field label="Type"><Select value={form.kind} onChange={v => setForm({ ...form, kind: v })} options={[{ value: 'api_key', label: 'API key' }, { value: 'token', label: 'Token' }, { value: 'note', label: 'Secret note' }]} /></Field>
          </div>
          <Field label="Value" hint={form.name ? `Agents read it as $${envName(form.name)}` : ''}><input className="input mono" type="password" autoComplete="off" value={form.value} onChange={e => setForm({ ...form, value: e.target.value })} /></Field>
        </Modal>
      )}
    </div>
  );
}

export default function SettingsPage() {
  const { route, go, settings, refresh } = useApp();
  const [section = 'general', sub] = route.args;
  const setS = async body => { await api('/settings', { method: 'PATCH', body }); refresh(); };
  const [name, setName] = useState(settings.serverName);

  return (
    <div className="split">
      <aside className="list-pane">
        <div className="pane-title"><span className="dot-accent" /> {settings.serverName}</div>
        <div className="list-scroll">
          {SECTIONS.map(s => <button key={s.id} className={`nav-item ${section === s.id ? 'active' : ''}`} onClick={() => go('settings', s.id)}><Icon name={s.icon} size={16} /> {s.label}</button>)}
        </div>
      </aside>
      <section className="page">
        {section === 'general' && (
          <div className="settings-body">
            <h2>General</h2>
            <div className="card-box">
              <Row title="Workspace Name" sub="Shown at the top of Settings."><input className="input" style={{ width: 220 }} value={name} onChange={e => setName(e.target.value)} onBlur={() => setS({ serverName: name })} /></Row>
              <Row title="Data Folder" sub="Database, agent workspaces and uploads live in the project's data folder. Back it up to keep everything." />
              <Row title="Network" sub="The server listens on localhost:4317 only. Nothing is reachable from other devices." />
            </div>
          </div>
        )}
        {section === 'providers' && (sub ? <ProviderDetail id={sub} back={() => go('settings', 'providers')} /> : <Providers open={id => go('settings', 'providers', id)} />)}
        {section === 'defaults' && (
          <div className="settings-body">
            <h2>Agent Defaults</h2>
            <h4 className="sub-head">Threads and Timezone</h4>
            <div className="card-box">
              <Row title="Timezone" sub="Agents see this time, and routines run in this Mac’s local time.">
                <input className="input" style={{ width: 220 }} defaultValue={settings.timezone} onBlur={e => setS({ timezone: e.target.value })} />
              </Row>
              <Row title="Threads at the Same Time" sub="How many agent runs can work at once. More uses more memory and rate limit. Extra tasks wait in line.">
                <Select value={String(settings.maxThreads)} onChange={v => setS({ maxThreads: Number(v) })} options={[{ value: '0', label: 'No limit' }, ...[1, 2, 3, 4, 6, 8].map(n => ({ value: String(n), label: String(n) }))]} />
              </Row>
            </div>
          </div>
        )}
        {section === 'memory' && (
          <div className="settings-body">
            <h2>Memory</h2>
            <div className="card-box">
              <Row title="Memories per Agent" sub="When an agent is full, it asks which memory to forget.">
                <Select value={String(settings.memoriesPerAgent)} onChange={v => setS({ memoriesPerAgent: Number(v) })} options={['32', '64', '128', '256', '512']} />
              </Row>
              <Row title="How Memory Works" sub="Claude agents call a save_memory tool when you share a lasting preference. Every agent gets its saved memories in each chat. Edit them in an agent’s settings." />
            </div>
          </div>
        )}
        {section === 'vault' && <Vault />}
      </section>
    </div>
  );
}
