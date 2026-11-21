import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ReactFlow, ReactFlowProvider, Background, Controls, MiniMap, Handle, Position,
  addEdge, applyEdgeChanges, applyNodeChanges, useReactFlow,
} from '@xyflow/react';
import '@xyflow/react/dist/style.css';
import { api, onEvent } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Field, Select, Empty, timeAgo } from '../ui.jsx';

const TYPES = {
  trigger: { label: 'Trigger', icon: 'bolt', color: '#f59e0b', group: 'Inputs', blurb: 'Starts the workflow' },
  prompt: { label: 'Prompt', icon: 'file', color: '#60a5fa', group: 'Inputs', blurb: 'Fixed text, can use {{input}}' },
  llm: { label: 'LLM', icon: 'spark', color: '#a78bfa', group: 'Steps', blurb: 'One model call, no tools' },
  agent: { label: 'Agent', icon: 'agents', color: '#2dd4bf', group: 'Steps', blurb: 'Hand the input to an agent' },
  condition: { label: 'Condition', icon: 'workflows', color: '#f472b6', group: 'Flow', blurb: 'Branch on the text' },
  approval: { label: 'Approval', icon: 'check', color: '#fb923c', group: 'Flow', blurb: 'Pause until you approve' },
  output: { label: 'Output', icon: 'send', color: '#34d399', group: 'Flow', blurb: 'The final result' },
};
const DEFAULTS = {
  trigger: { kind: 'manual', freq: 'daily', time: '09:00', weekday: 1 },
  prompt: { text: '' },
  llm: { model: 'claude-haiku-5-5', prompt: 'Summarize this in three bullets:\n\n{{input}}' },
  agent: { agentId: '', prompt: '{{input}}' },
  condition: { mode: 'contains', value: '' },
  approval: { message: 'Approve before continuing?' },
  output: {},
};

function summary(type, d, agents) {
  if (type === 'trigger') return d.kind === 'schedule' ? `${d.freq} at ${d.time}` : d.kind === 'webhook' ? 'On webhook call' : 'Run manually';
  if (type === 'prompt') return d.text?.slice(0, 60) || 'Empty prompt';
  if (type === 'llm') return d.model;
  if (type === 'agent') return agents.find(a => a.id === d.agentId)?.name || 'Pick an agent';
  if (type === 'condition') return d.mode === 'empty' ? 'If empty' : `If ${d.mode === 'not_contains' ? 'not ' : ''}contains “${d.value || '…'}”`;
  if (type === 'approval') return d.message;
  return 'Collects the result';
}

function FlowNode({ data, type, selected }) {
  const t = TYPES[type];
  return (
    <div className={`wf-node ${selected ? 'sel' : ''} ${data.runState || ''}`} style={{ '--c': t.color }}>
      {type !== 'trigger' && <Handle type="target" position={Position.Left} />}
      <div className="wf-node-head"><span className="wf-ico"><Icon name={t.icon} size={14} /></span>{data.label || t.label}</div>
      <div className="wf-node-sub">{data.summary}</div>
      {type === 'condition' ? <>
        <Handle type="source" id="true" position={Position.Right} style={{ top: '38%' }} />
        <Handle type="source" id="false" position={Position.Right} style={{ top: '74%' }} />
        <span className="wf-branch yes">Yes</span><span className="wf-branch no">No</span>
      </> : type !== 'output' && <Handle type="source" position={Position.Right} />}
    </div>
  );
}
const nodeTypes = Object.fromEntries(Object.keys(TYPES).map(k => [k, FlowNode]));

function Inspector({ node, onChange, onDelete, agents, webhook }) {
  const d = node.data;
  const set = (k, v) => onChange({ ...d, [k]: v });
  return (
    <aside className="wf-inspector">
      <div className="panel-head"><span className="wf-ico" style={{ '--c': TYPES[node.type].color }}><Icon name={TYPES[node.type].icon} size={14} /></span><h3>{TYPES[node.type].label}</h3><div className="spacer" />
        <button className="icon-btn" onClick={onDelete} aria-label="Delete step"><Icon name="trash" size={15} /></button></div>
      <div className="panel-body">
        <Field label="Label"><input className="input" value={d.label || ''} placeholder={TYPES[node.type].label} onChange={e => set('label', e.target.value)} /></Field>
        {node.type === 'trigger' && <>
          <Field label="Starts When"><Select value={d.kind} onChange={v => set('kind', v)} options={[{ value: 'manual', label: 'I click Run' }, { value: 'schedule', label: 'On a schedule' }, { value: 'webhook', label: 'A webhook is called' }]} /></Field>
          {d.kind === 'schedule' && <div className="two-col">
            <Field label="Repeat"><Select value={d.freq} onChange={v => set('freq', v)} options={['hourly', 'daily', 'weekdays', 'weekly', 'monthly']} /></Field>
            <Field label="Time"><input type="time" className="input" value={d.time} onChange={e => set('time', e.target.value)} /></Field>
          </div>}
          {d.kind === 'webhook' && <Field label="Webhook URL" hint="POST JSON here; it becomes {{trigger}} and the first step's input. Local to this Mac only."><input className="input mono" readOnly value={webhook} onFocus={e => e.target.select()} /></Field>}
        </>}
        {node.type === 'prompt' && <Field label="Text" hint="Use {{input}} for the previous step's output and {{trigger}} for the trigger payload."><textarea className="input" rows={6} value={d.text} onChange={e => set('text', e.target.value)} /></Field>}
        {node.type === 'llm' && <>
          <Field label="Model"><Select value={d.model} onChange={v => set('model', v)} options={['claude-haiku-5-5', 'claude-sonnet-5-5', 'claude-opus-5-5']} /></Field>
          <Field label="Prompt" hint="Runs through your Claude Code sign-in, without tools."><textarea className="input" rows={6} value={d.prompt} onChange={e => set('prompt', e.target.value)} /></Field>
        </>}
        {node.type === 'agent' && <>
          <Field label="Agent"><Select value={d.agentId} onChange={v => set('agentId', v)} options={[{ value: '', label: 'Pick an agent' }, ...agents.map(a => ({ value: a.id, label: `${a.avatar} ${a.name}` }))]} /></Field>
          <Field label="Message" hint="The agent gets its tools, skills, memories and connected apps."><textarea className="input" rows={6} value={d.prompt} onChange={e => set('prompt', e.target.value)} /></Field>
        </>}
        {node.type === 'condition' && <>
          <Field label="Check"><Select value={d.mode} onChange={v => set('mode', v)} options={[{ value: 'contains', label: 'Text contains' }, { value: 'not_contains', label: 'Text does not contain' }, { value: 'empty', label: 'Text is empty' }]} /></Field>
          {d.mode !== 'empty' && <Field label="Value" hint="Case-insensitive."><input className="input" value={d.value} onChange={e => set('value', e.target.value)} /></Field>}
        </>}
        {node.type === 'approval' && <Field label="Question" hint="The run pauses here until you approve or reject it in Runs."><input className="input" value={d.message} onChange={e => set('message', e.target.value)} /></Field>}
      </div>
    </aside>
  );
}

function Editor({ wf, onRenamed }) {
  const { agents, go } = useApp();
  const [nodes, setNodes] = useState(() => wf.graph.nodes);
  const [edges, setEdges] = useState(() => wf.graph.edges);
  const [name, setName] = useState(wf.name);
  const [sel, setSel] = useState(null);
  const [menu, setMenu] = useState(false);
  const [runs, setRuns] = useState([]);
  const [showRuns, setShowRuns] = useState(false);
  const [err, setErr] = useState('');
  const rf = useReactFlow();
  const first = useRef(true);

  const loadRuns = () => api(`/workflows/${wf.id}/runs`).then(setRuns);
  useEffect(() => { loadRuns(); }, [wf.id]);
  useEffect(() => onEvent(e => {
    if (e.workflowId !== wf.id) return;
    if (e.type === 'workflow_run') { loadRuns(); setShowRuns(true); }
    if (e.type === 'workflow_error') setErr(e.error);
  }), [wf.id]);

  // Autosave the graph.
  useEffect(() => {
    if (first.current) { first.current = false; return; }
    const t = setTimeout(() => {
      const clean = nodes.map(({ id, type, position, data }) => ({ id, type, position, data: { ...data, summary: undefined, runState: undefined } }));
      api(`/workflows/${wf.id}`, { method: 'PUT', body: { graph: { nodes: clean, edges: edges.map(({ id, source, target, sourceHandle }) => ({ id, source, target, sourceHandle })) } } });
    }, 500);
    return () => clearTimeout(t);
  }, [nodes, edges]);

  const latest = runs[0];
  const view = useMemo(() => nodes.map(n => {
    const entry = latest && [...latest.log].reverse().find(l => l.nodeId === n.id);
    return { ...n, data: { ...n.data, summary: summary(n.type, n.data, agents), runState: entry ? `run-${entry.status}` : '' } };
  }), [nodes, agents, latest]);

  const onNodesChange = useCallback(ch => setNodes(ns => applyNodeChanges(ch, ns)), []);
  const onEdgesChange = useCallback(ch => setEdges(es => applyEdgeChanges(ch, es)), []);
  const onConnect = useCallback(c => setEdges(es => addEdge({ ...c, id: `e${Date.now()}` }, es)), []);

  function add(type) {
    setMenu(false);
    if (type === 'trigger' && nodes.some(n => n.type === 'trigger')) { setErr('A workflow has one trigger.'); return; }
    const center = rf.screenToFlowPosition({ x: window.innerWidth / 2, y: window.innerHeight / 2 });
    const last = nodes[nodes.length - 1];
    const pos = last ? { x: last.position.x + 260, y: last.position.y } : center;
    const id = `${type}-${Math.random().toString(36).slice(2, 8)}`;
    const data = { ...DEFAULTS[type], ...(type === 'agent' ? { agentId: agents[0]?.id || '' } : {}) };
    setNodes(ns => [...ns, { id, type, position: pos, data }]);
    if (last && last.type !== 'output' && last.type !== 'condition') setEdges(es => [...es, { id: `e${Date.now()}`, source: last.id, target: id }]);
    setSel(id);
  }

  async function runNow() {
    setErr('');
    try { await api(`/workflows/${wf.id}/run`, { body: {} }); setShowRuns(true); } catch (e) { setErr(e.message); }
  }

  const selected = nodes.find(n => n.id === sel);
  const groups = ['Inputs', 'Steps', 'Flow'];

  return (
    <div className="wf-editor">
      <header className="wf-top">
        <button className="icon-btn" onClick={() => go('workflows')} aria-label="All workflows"><Icon name="back" /></button>
        <input className="title-input" value={name} onChange={e => setName(e.target.value)} onBlur={() => { api(`/workflows/${wf.id}`, { method: 'PUT', body: { name } }); onRenamed?.(); }} aria-label="Workflow name" />
        <div className="spacer" />
        {err && <span className="err-text">{err}</span>}
        <button className={`btn ghost sm ${showRuns ? 'on' : ''}`} onClick={() => setShowRuns(!showRuns)}><Icon name="clock" size={14} /> Runs</button>
        <button className="btn primary sm" onClick={runNow} disabled={!nodes.some(n => n.type === 'trigger')}><Icon name="play" size={13} /> Run Workflow</button>
      </header>
      <div className="wf-body">
        <div className="wf-canvas">
          <ReactFlow nodes={view} edges={edges} nodeTypes={nodeTypes} onNodesChange={onNodesChange} onEdgesChange={onEdgesChange} onConnect={onConnect}
            onNodeClick={(_, n) => setSel(n.id)} onPaneClick={() => setSel(null)} fitView={nodes.length > 0} colorMode="dark" deleteKeyCode={['Backspace', 'Delete']}
            defaultEdgeOptions={{ animated: true }} proOptions={{ hideAttribution: true }}>
            <Background gap={22} size={1} color="#2a2f35" />
            <Controls showInteractive={false} />
            <MiniMap pannable zoomable maskColor="rgba(0,0,0,.6)" nodeColor={n => TYPES[n.type]?.color} />
          </ReactFlow>
          {!nodes.length && (
            <div className="wf-start">
              <span className="wf-ico big" style={{ '--c': TYPES.trigger.color }}><Icon name="bolt" size={20} /></span>
              <div>Start with a trigger</div>
              <button className="btn" onClick={() => add('trigger')}><Icon name="plus" size={14} /> Add Trigger</button>
            </div>
          )}
          <div className="wf-toolbar">
            <button className="btn primary sm" onClick={() => setMenu(!menu)}><Icon name="plus" size={14} /> Add Node</button>
            {menu && (
              <div className="menu up" onMouseLeave={() => setMenu(false)}>
                {groups.map(g => <React.Fragment key={g}>
                  <div className="menu-label">{g}</div>
                  {Object.entries(TYPES).filter(([, t]) => t.group === g).map(([k, t]) => (
                    <button key={k} className="menu-item" onClick={() => add(k)}><span className="wf-ico" style={{ '--c': t.color }}><Icon name={t.icon} size={13} /></span>{t.label}<span className="muted small">{t.blurb}</span></button>
                  ))}
                </React.Fragment>)}
              </div>
            )}
          </div>
        </div>
        {selected && <Inspector key={selected.id} node={selected} agents={agents} webhook={wf.webhook}
          onChange={data => setNodes(ns => ns.map(n => n.id === selected.id ? { ...n, data } : n))}
          onDelete={() => { setNodes(ns => ns.filter(n => n.id !== sel)); setEdges(es => es.filter(e => e.source !== sel && e.target !== sel)); setSel(null); }} />}
        {showRuns && !selected && (
          <aside className="wf-inspector">
            <div className="panel-head"><Icon name="clock" /><h3>Runs</h3><div className="spacer" /><button className="icon-btn" onClick={() => setShowRuns(false)} aria-label="Close"><Icon name="close" /></button></div>
            <div className="panel-body">
              {!runs.length && <div className="muted">No runs yet.</div>}
              {runs.map(r => (
                <div key={r.id} className="run-card">
                  <div className="run-head"><span className={`status-dot ${r.status}`} /><b>{r.status.replace('_', ' ')}</b><span className="muted small">{r.trigger} · {timeAgo(r.started_at)}</span></div>
                  {r.log.map((l, i) => (
                    <div key={i} className={`run-step ${l.status}`}>
                      <div className="run-step-head"><span className={`status-dot ${l.status}`} />{l.label}
                        {l.threadId && <button className="link" onClick={() => go('agents', nodes.find(n => n.id === l.nodeId)?.data.agentId, l.threadId)}>Open chat</button>}</div>
                      {l.output && <div className="run-out">{l.output.slice(0, 600)}</div>}
                    </div>
                  ))}
                  {r.status === 'waiting_approval' && (
                    <div className="approve-row">
                      <button className="btn primary sm" onClick={() => api(`/workflow-runs/${r.id}/approve`, { body: { approved: true } })}>Approve</button>
                      <button className="btn ghost sm" onClick={() => api(`/workflow-runs/${r.id}/approve`, { body: { approved: false } })}>Reject</button>
                    </div>
                  )}
                </div>
              ))}
            </div>
          </aside>
        )}
      </div>
    </div>
  );
}

export default function WorkflowsPage() {
  const { route, go } = useApp();
  const [list, setList] = useState(null);
  const [wf, setWf] = useState(null);
  const id = route.args[0];

  const loadList = () => api('/workflows').then(setList);
  useEffect(() => { loadList(); }, []);
  useEffect(() => { setWf(null); if (id) api(`/workflows/${id}`).then(setWf).catch(() => go('workflows')); }, [id]);

  async function create() {
    const { id } = await api('/workflows', { body: { name: 'Untitled workflow' } });
    go('workflows', id);
  }

  if (id) return wf ? <ReactFlowProvider><Editor key={wf.id} wf={wf} onRenamed={loadList} /></ReactFlowProvider> : null;
  return (
    <div className="page narrow">
      <header className="page-head"><h2>Workflows</h2><div className="spacer" /><button className="btn primary" onClick={create}><Icon name="plus" size={15} /> New Workflow</button></header>
      <p className="muted">Chain a trigger, model calls, agents, conditions and approvals. Steps pass their text to the next step.</p>
      {list && !list.length && <Empty icon="workflows" title="No workflows yet">Create one and start with a trigger.</Empty>}
      <div className="card-grid">
        {list?.map(w => (
          <div key={w.id} className="card clickable" onClick={() => go('workflows', w.id)} role="button" tabIndex={0}>
            <div className="card-title"><Icon name="workflows" size={16} /> {w.name}</div>
            <div className="muted small">Edited {timeAgo(w.updated_at)}{w.last_status ? ` · last run ${w.last_status.replace('_', ' ')}` : ''}{w.next_run ? ` · next ${new Date(w.next_run).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })}` : ''}</div>
            <button className="icon-btn corner" onClick={async e => { e.stopPropagation(); if (confirm(`Delete “${w.name}”?`)) { await api(`/workflows/${w.id}`, { method: 'DELETE' }); loadList(); } }} aria-label="Delete workflow"><Icon name="trash" size={15} /></button>
          </div>
        ))}
      </div>
    </div>
  );
}
