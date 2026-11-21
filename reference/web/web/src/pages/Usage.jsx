import React, { useEffect, useState } from 'react';
import { api, onEvent } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Select, Mark, money, tokens } from '../ui.jsx';

function DailyChart({ daily, metric }) {
  const [hover, setHover] = useState(null);
  const W = 640, H = 180, pad = 4;
  const vals = daily.map(d => d[metric]);
  const max = Math.max(...vals, metric === 'cost' ? 0.01 : 10);
  const bw = (W - pad * 2) / daily.length;
  const fmt = v => metric === 'cost' ? money(v) : tokens(v);
  return (
    <div className="chart">
      <svg viewBox={`0 0 ${W} ${H + 22}`} preserveAspectRatio="none" role="img" aria-label={`Daily ${metric}`}>
        {[0.25, 0.5, 0.75, 1].map(f => <line key={f} x1="0" x2={W} y1={H - H * f} y2={H - H * f} className="grid-line" />)}
        {daily.map((d, i) => {
          const h = (d[metric] / max) * (H - 8);
          return (
            <g key={d.day} onMouseEnter={() => setHover(i)} onMouseLeave={() => setHover(null)}>
              <rect x={pad + i * bw} y={0} width={bw} height={H} fill="transparent" />
              <rect x={pad + i * bw + bw * 0.15} y={H - h} width={bw * 0.7} height={Math.max(h, d[metric] ? 2 : 0)} rx="2" className={`bar ${hover === i ? 'hot' : ''}`} />
              {(i % Math.ceil(daily.length / 6) === 0) && <text x={pad + i * bw + bw / 2} y={H + 16} className="axis-label" textAnchor="middle">{new Date(d.day + 'T12:00').toLocaleDateString([], { month: 'short', day: 'numeric' })}</text>}
            </g>
          );
        })}
      </svg>
      <div className="chart-max muted small">{fmt(max)}</div>
      {hover !== null && <div className="chart-tip">{new Date(daily[hover].day + 'T12:00').toLocaleDateString([], { weekday: 'short', month: 'short', day: 'numeric' })}: <b>{fmt(daily[hover][metric])}</b></div>}
    </div>
  );
}

export default function UsagePage() {
  const { agents, providers } = useApp();
  const [days, setDays] = useState('30');
  const [agent, setAgent] = useState('');
  const [tab, setTab] = useState('agent');
  const [metric, setMetric] = useState('cost');
  const [u, setU] = useState(null);

  const load = () => api(`/usage?days=${days}${agent ? `&agent=${agent}` : ''}`).then(setU);
  useEffect(() => { load(); }, [days, agent]);
  useEffect(() => onEvent(e => { if (e.type === 'usage_changed') load(); }), [days, agent]);
  if (!u) return null;
  const t = u.totals;
  const rows = u.breakdown[tab];
  const totalCost = rows.reduce((s, r) => s + r.cost, 0) || 1;
  const totalTok = rows.reduce((s, r) => s + r.tokens, 0) || 1;

  return (
    <div className="page">
      <header className="page-head">
        <h2>Usage</h2>
        <div className="spacer" />
        <Select value={agent} onChange={setAgent} options={[{ value: '', label: 'All agents' }, ...agents.map(a => ({ value: a.id, label: a.name }))]} aria-label="Agent" />
        <Select value={metric} onChange={setMetric} options={[{ value: 'cost', label: 'Cost' }, { value: 'tokens', label: 'Tokens' }]} aria-label="Metric" />
        <Select value={days} onChange={setDays} options={[{ value: '7', label: '7 days' }, { value: '30', label: '30 days' }, { value: '90', label: '90 days' }]} aria-label="Range" />
        <button className="icon-btn" onClick={load} aria-label="Refresh"><Icon name="refresh" /></button>
      </header>

      <div className="usage-top">
        <div className="usage-total">
          <div className="big-num">{money(t.cost)}</div>
          <div className="muted small">{t.runs} runs · estimate from Claude Code · USD</div>
          <div className="prov-costs">
            {u.byProvider.map(p => (
              <div key={p.key} className="prov-cost">
                <Mark id={p.key} size={18} /><span>{providers.find(x => x.id === p.key)?.name || p.key}</span>
                <span className="spacer" />
                <b>{p.key === 'claude' ? money(p.cost) : `${tokens(p.tokens)} tok`}</b>
              </div>
            ))}
          </div>
          {t.unpricedRuns > 0 && <p className="muted small">{t.unpricedRuns} runs on other providers show tokens only. Their CLIs don’t report a price, and subscription use isn’t billed per token.</p>}
        </div>
        <div className="usage-chart">
          <div className="chart-title">Daily {metric === 'cost' ? 'Cost' : 'Tokens'}</div>
          <DailyChart daily={u.daily} metric={metric} />
        </div>
      </div>

      <h4 className="sub-head">Totals</h4>
      <div className="stat-grid">
        <div className="stat"><div className="muted small">Input Tokens</div><div className="stat-num">{tokens(t.input)}</div></div>
        <div className="stat"><div className="muted small">Output Tokens</div><div className="stat-num">{tokens(t.output)}</div></div>
        <div className="stat"><div className="muted small">Cache Reads</div><div className="stat-num">{tokens(t.cacheRead)}</div></div>
        <div className="stat"><div className="muted small">Cache Writes</div><div className="stat-num">{tokens(t.cacheWrite)}</div></div>
        <div className="stat"><div className="muted small">Runs</div><div className="stat-num">{t.runs}</div></div>
      </div>

      <div className="sub-head-row">
        <h4 className="sub-head">Breakdown</h4>
        <div className="seg">
          {['model', 'agent', 'day', 'skill', 'source'].map(k => <button key={k} className={tab === k ? 'on' : ''} onClick={() => setTab(k)}>{k[0].toUpperCase() + k.slice(1)}</button>)}
        </div>
      </div>
      <table className="table">
        <thead><tr><th>{tab[0].toUpperCase() + tab.slice(1)}</th><th className="num">Runs</th><th className="num">Cost</th><th className="num">Share</th><th className="num">Tokens</th></tr></thead>
        <tbody>
          {rows.map(r => (
            <tr key={r.key}>
              <td>{tab === 'day' ? new Date(r.key + 'T12:00').toLocaleDateString([], { weekday: 'short', month: 'short', day: 'numeric' }) : r.key}</td>
              <td className="num">{r.runs}</td>
              <td className="num">{money(r.cost)}</td>
              <td className="num"><span className="share-bar"><span style={{ width: `${(metric === 'cost' ? r.cost / totalCost : r.tokens / totalTok) * 100}%` }} /></span>{((metric === 'cost' ? r.cost / totalCost : r.tokens / totalTok) * 100).toFixed(1)}%</td>
              <td className="num">{tokens(r.tokens)}</td>
            </tr>
          ))}
          {!rows.length && <tr><td colSpan={5} className="muted center">No runs in this range.</td></tr>}
        </tbody>
      </table>
      {tab === 'skill' && <p className="muted small">A run counts toward every skill its agent had assigned at the time.</p>}
    </div>
  );
}
