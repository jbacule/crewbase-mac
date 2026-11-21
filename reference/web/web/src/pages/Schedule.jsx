import React, { useEffect, useMemo, useState } from 'react';
import { api, onEvent } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Modal, Field, Select, Toggle, Avatar } from '../ui.jsx';

const FREQ = [
  { value: 'hourly', label: 'Every hour' }, { value: 'daily', label: 'Every day' }, { value: 'weekdays', label: 'Weekdays' },
  { value: 'weekly', label: 'Every week' }, { value: 'monthly', label: 'Every month' },
];
const DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const sameDay = (a, b) => a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
const hm = t => new Date(t).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });

function RoutineEditor({ routine, onClose, onSaved }) {
  const { agents, go } = useApp();
  const [r, setR] = useState(routine);
  const [err, setErr] = useState('');
  const set = (k, v) => setR(x => ({ ...x, [k]: v }));
  const isNew = !routine.id;

  async function save() {
    setErr('');
    try {
      const body = { agent_id: r.agent_id, name: r.name, instruction: r.instruction, freq: r.freq, weekday: Number(r.weekday), monthday: Number(r.monthday), time: r.time, active: r.active ? 1 : 0, silent_token: r.silent_token ? 1 : 0 };
      if (!body.instruction.trim()) throw new Error('Describe what the agent should do.');
      if (isNew) await api('/routines', { body }); else await api(`/routines/${r.id}`, { method: 'PATCH', body });
      onSaved(); onClose();
    } catch (e) { setErr(e.message); }
  }
  return (
    <Modal title={isNew ? 'Create Routine' : 'Edit Routine'} onClose={onClose} width={560} footer={<>
      {!isNew && <button className="btn danger ghost" onClick={async () => { if (confirm('Delete this routine?')) { await api(`/routines/${r.id}`, { method: 'DELETE' }); onSaved(); onClose(); } }}>Delete</button>}
      {!isNew && <button className="btn ghost" onClick={async () => { await api(`/routines/${r.id}/run`, { body: {} }); onClose(); }}><Icon name="play" size={14} /> Test Run</button>}
      <div className="spacer" />
      <button className="btn ghost" onClick={onClose}>Cancel</button>
      <button className="btn primary" onClick={save}>{isNew ? 'Create Routine' : 'Save Changes'}</button>
    </>}>
      {err && <div className="banner error">{err}</div>}
      <div className="two-col">
        <Field label="Name"><input className="input" value={r.name} placeholder="Morning brief" onChange={e => set('name', e.target.value)} /></Field>
        <Field label="Agent"><Select value={r.agent_id} onChange={v => set('agent_id', v)} options={agents.map(a => ({ value: a.id, label: `${a.avatar} ${a.name}` }))} /></Field>
      </div>
      <Field label="When to Run">
        <div className="when-row">
          <Select value={r.freq} onChange={v => set('freq', v)} options={FREQ} />
          {r.freq === 'weekly' && <Select value={String(r.weekday)} onChange={v => set('weekday', v)} options={DAYS.map((d, i) => ({ value: String(i), label: d }))} />}
          {r.freq === 'monthly' && <Select value={String(r.monthday)} onChange={v => set('monthday', v)} options={Array.from({ length: 28 }, (_, i) => String(i + 1))} />}
          <span className="muted">at</span>
          <input type="time" className="input time" value={r.time} onChange={e => set('time', e.target.value)} />
        </div>
      </Field>
      <Field label="Instruction" hint="Runs as a new chat with this agent. Each run leaves a short note on the calendar.">
        <textarea className="input" rows={5} value={r.instruction} placeholder="Describe what this agent should do." onChange={e => set('instruction', e.target.value)} />
      </Field>
      <div className="row"><div className="row-text"><div className="row-title">Stay Silent When Nothing’s New</div><div className="row-sub">The agent can reply [[no-update]] and the run is marked as nothing to report.</div></div><Toggle checked={!!r.silent_token} onChange={v => set('silent_token', v)} label="Silent" /></div>
      <div className="row"><div className="row-text"><div className="row-title">Active</div></div><Toggle checked={!!r.active} onChange={v => set('active', v)} label="Active" /></div>
      {r.history?.length > 0 && <>
        <div className="section-label">History</div>
        {r.history.slice(-6).reverse().map(h => (
          <div key={h.id} className="history-row" onClick={() => { onClose(); go('agents', r.agent_id, h.thread_id); }} role="button" tabIndex={0}>
            <span className={`status-dot ${h.status}`} /><span className="muted small nowrap">{new Date(h.at).toLocaleString([], { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' })}</span><span className="ellipsis">{h.note || '…'}</span>
          </div>
        ))}
      </>}
    </Modal>
  );
}

export default function SchedulePage() {
  const { agents, go } = useApp();
  const [month, setMonth] = useState(() => { const d = new Date(); d.setDate(1); d.setHours(0, 0, 0, 0); return d; });
  const [data, setData] = useState({ routines: [], runs: [] });
  const [editing, setEditing] = useState(null);

  const gridStart = useMemo(() => { const d = new Date(month); d.setDate(1 - d.getDay()); return d; }, [month]);
  const days = useMemo(() => Array.from({ length: 42 }, (_, i) => { const d = new Date(gridStart); d.setDate(d.getDate() + i); return d; }), [gridStart]);
  const load = () => api(`/routines?from=${days[0].getTime()}&to=${days[41].getTime() + 864e5}`).then(setData);
  useEffect(() => { load(); }, [month]);
  useEffect(() => onEvent(e => { if (e.type === 'routine_changed') load(); }), [month]);

  const today = new Date();
  const byId = Object.fromEntries(data.routines.map(r => [r.id, r]));
  const openRoutine = r => setEditing({ ...r, history: data.runs.filter(x => x.routine_id === r.id) });
  const blank = () => ({ agent_id: agents[0]?.id, name: '', instruction: '', freq: 'daily', weekday: 1, monthday: 1, time: '09:00', active: 1, silent_token: 1 });

  return (
    <div className="page full">
      <header className="page-head">
        <h2>{month.toLocaleDateString([], { month: 'long', year: 'numeric' })}</h2>
        <button className="icon-btn" onClick={() => setMonth(m => new Date(m.getFullYear(), m.getMonth() - 1, 1))} aria-label="Previous month"><Icon name="back" /></button>
        <button className="btn ghost sm" onClick={() => { const d = new Date(); d.setDate(1); d.setHours(0, 0, 0, 0); setMonth(d); }}>Today</button>
        <button className="icon-btn" onClick={() => setMonth(m => new Date(m.getFullYear(), m.getMonth() + 1, 1))} aria-label="Next month"><Icon name="chevron" /></button>
        <div className="spacer" />
        <span className="muted small">Times in {Intl.DateTimeFormat().resolvedOptions().timeZone}</span>
        <button className="btn primary" onClick={() => setEditing(blank())}><Icon name="plus" size={15} /> Create Routine</button>
      </header>

      {data.routines.length > 0 && (
        <div className="routine-strip">
          {data.routines.map(r => (
            <button key={r.id} className={`routine-pill ${r.active ? '' : 'off'}`} onClick={() => openRoutine(r)}>
              <Avatar agent={{ avatar: r.avatar, color: r.color }} size={20} /> {r.name}
              <span className="muted small">{FREQ.find(f => f.value === r.freq)?.label.toLowerCase()} · {r.time}</span>
            </button>
          ))}
        </div>
      )}

      <div className="cal">
        {['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].map(d => <div key={d} className="cal-dow">{d}</div>)}
        {days.map(d => {
          const runs = data.runs.filter(x => sameDay(new Date(x.at), d));
          const upcoming = data.routines.flatMap(r => r.upcoming.filter(t => sameDay(new Date(t), d)).map(t => ({ r, t })));
          return (
            <div key={d.toISOString()} className={`cal-cell ${d.getMonth() !== month.getMonth() ? 'dim' : ''} ${sameDay(d, today) ? 'today' : ''}`}>
              <div className="cal-num">{d.getDate()}</div>
              {runs.map(x => (
                <button key={x.id} className={`cal-ev done ${x.status}`} onClick={() => go('agents', x.agent_id, x.thread_id)} title={x.note}>
                  <span className="ev-time">{x.status === 'running' ? '⋯' : '✓'} {hm(x.at)}</span><span className="ev-name">{x.name}</span>
                  {x.note && <span className="ev-note">{x.note}</span>}
                </button>
              ))}
              {upcoming.slice(0, 3).map(({ r, t }) => (
                <button key={`${r.id}-${t}`} className="cal-ev" onClick={() => openRoutine(byId[r.id])}>
                  <span className="ev-time">{hm(t)}</span><span className="ev-name">{r.name}</span>
                </button>
              ))}
              {upcoming.length > 3 && <span className="muted small">+{upcoming.length - 3} more</span>}
            </div>
          );
        })}
      </div>

      {!data.routines.length && (
        <div className="cal-empty">
          <h2>Set it once.<br /><span className="accent">Wake up to it done.</span></h2>
          <p className="muted">Agents keep their own schedule. Each run leaves a note.</p>
          <button className="btn primary" onClick={() => setEditing(blank())}>Create Routine</button>
        </div>
      )}
      {editing && <RoutineEditor routine={editing} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}
