// Workflow engine: walks the node graph from the trigger, passing text along edges.
// Node types: trigger, prompt, agent, llm, condition, approval, output.
import { spawn } from 'node:child_process';
import { get, run, uid, now, patch, agentDir, DATA_DIR } from './db.js';
import { runAgent, createThread, addMessage } from './runner.js';
import { binPath, detectProviders, providerConfig } from './providers.js';
import { emit } from './events.js';

const fill = (tpl, ctx) => String(tpl || '').replace(/\{\{\s*(input|trigger)\s*\}\}/g, (_, k) => ctx[k] ?? '');

function oneShotClaude(prompt, model, workflowRunId) {
  return new Promise(resolve => {
    const cfg = providerConfig('claude');
    const env = { ...process.env };
    if (cfg.apiKey) env.ANTHROPIC_API_KEY = cfg.apiKey;
    const args = ['-p', prompt, '--output-format', 'json', '--model', model || 'claude-haiku-5-5',
      '--tools', '', '--setting-sources', '', '--strict-mcp-config', '--no-session-persistence'];
    const p = spawn(binPath('claude'), args, { cwd: DATA_DIR, env, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '', err = '';
    p.stdout.on('data', d => out += d);
    p.stderr.on('data', d => err += d);
    p.on('close', () => {
      try {
        const r = JSON.parse(out);
        const u = r.usage || {};
        run(`INSERT INTO runs (id, agent_id, thread_id, source, provider, model, status, cost_usd, input_tokens, output_tokens, cache_read, cache_write, started_at, finished_at)
             VALUES (?, NULL, ?, 'workflow', 'claude', ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          uid(), workflowRunId, model, r.is_error ? 'error' : 'done', r.total_cost_usd || 0,
          (u.input_tokens || 0) + (u.cache_creation_input_tokens || 0), u.output_tokens || 0, u.cache_read_input_tokens || 0, u.cache_creation_input_tokens || 0, now(), now());
        emit('usage_changed');
        resolve(r.is_error ? { error: r.result } : { text: r.result });
      } catch { resolve({ error: err.trim().slice(-500) || 'LLM step failed' }); }
    });
  });
}

async function execNode(node, input, ctx, wfRunId, wfName) {
  const d = node.data || {};
  switch (node.type) {
    case 'trigger': return { text: ctx.trigger };
    case 'prompt': return { text: fill(d.text, { ...ctx, input }) };
    case 'llm': {
      await detectProviders();
      const r = await oneShotClaude(fill(d.prompt || '{{input}}', { ...ctx, input }), d.model, wfRunId);
      return r.error ? { error: r.error } : { text: r.text };
    }
    case 'agent': {
      if (!d.agentId || !get('SELECT id FROM agents WHERE id = ?', d.agentId)) return { error: 'Pick an agent for this step.' };
      const prompt = fill(d.prompt || '{{input}}', { ...ctx, input });
      const threadId = createThread(d.agentId, `Workflow: ${wfName}`, 'workflow');
      addMessage(threadId, 'user', prompt);
      const r = await runAgent({ agentId: d.agentId, threadId, prompt, source: 'workflow' });
      return r.status === 'done' ? { text: r.text, threadId } : { error: r.error || r.status, threadId };
    }
    case 'condition': {
      const hay = String(input).toLowerCase();
      const needle = String(d.value || '').toLowerCase();
      let pass;
      if (d.mode === 'not_contains') pass = !hay.includes(needle);
      else if (d.mode === 'empty') pass = !hay.trim();
      else pass = hay.includes(needle);
      return { text: input, branch: pass ? 'true' : 'false' };
    }
    case 'approval': return { pause: true, text: input };
    case 'output': return { text: input, final: true };
    default: return { error: `Unknown step type ${node.type}` };
  }
}

/** Runs (or resumes) a workflow. Returns the run id. */
export async function runWorkflow(workflowId, trigger = 'manual', payload = '', resume = null) {
  const wf = get('SELECT * FROM workflows WHERE id = ?', workflowId);
  if (!wf) throw new Error('Workflow not found');
  const graph = JSON.parse(wf.graph);
  const byId = Object.fromEntries(graph.nodes.map(n => [n.id, n]));

  let runId, log, state;
  if (resume) {
    runId = resume.runId;
    const r = get('SELECT * FROM workflow_runs WHERE id = ?', runId);
    log = JSON.parse(r.log);
    state = JSON.parse(r.state);
  } else {
    const start = graph.nodes.find(n => n.type === 'trigger');
    if (!start) throw new Error('Add a trigger first.');
    runId = uid();
    log = [];
    state = { outputs: {}, queue: [start.id], ctx: { trigger: typeof payload === 'string' ? payload : JSON.stringify(payload) } };
    run(`INSERT INTO workflow_runs (id, workflow_id, status, trigger, log, state, started_at) VALUES (?, ?, 'running', ?, '[]', '{}', ?)`,
      runId, workflowId, trigger, now());
  }

  const save = (status, extra = {}) => {
    patch('workflow_runs', runId, { status, log: JSON.stringify(log), state: JSON.stringify(state), ...extra });
    emit('workflow_run', { workflowId, runId, status, log });
  };
  save('running');

  const inputFor = id => {
    const parents = graph.edges.filter(e => e.target === id && state.outputs[e.source] !== undefined);
    return parents.map(e => state.outputs[e.source]).join('\n\n');
  };
  const advance = (id, branch) => {
    for (const e of graph.edges.filter(e => e.source === id)) {
      if (branch && e.sourceHandle && e.sourceHandle !== branch) continue;
      if (!state.queue.includes(e.target)) state.queue.push(e.target);
    }
  };

  if (resume) {
    const nodeId = resume.nodeId;
    const entry = log.find(l => l.nodeId === nodeId && l.status === 'waiting');
    if (!resume.approved) {
      if (entry) entry.status = 'rejected';
      save('rejected', { waiting_node: null, finished_at: now() });
      return runId;
    }
    if (entry) entry.status = 'done';
    state.outputs[nodeId] = inputFor(nodeId);
    advance(nodeId);
  }

  let steps = 0;
  while (state.queue.length) {
    if (++steps > 100) { log.push({ nodeId: null, label: 'Stopped', status: 'error', output: 'More than 100 steps; check for a loop.', at: now() }); save('error', { finished_at: now() }); return runId; }
    const id = state.queue.shift();
    const node = byId[id];
    if (!node) continue;
    const input = node.type === 'trigger' ? state.ctx.trigger : inputFor(id);
    const entry = { nodeId: id, label: node.data?.label || node.type, status: 'running', output: '', at: now() };
    log.push(entry);
    save('running');
    let res;
    try { res = await execNode(node, input, state.ctx, runId, wf.name); } catch (e) { res = { error: e.message }; }
    if (res.error) {
      entry.status = 'error'; entry.output = res.error;
      save('error', { finished_at: now() });
      return runId;
    }
    if (res.pause) {
      entry.status = 'waiting'; entry.output = node.data?.message || 'Waiting for approval';
      save('waiting_approval', { waiting_node: id });
      return runId;
    }
    entry.status = 'done';
    entry.output = res.branch ? `Took the ${res.branch === 'true' ? 'Yes' : 'No'} branch` : String(res.text ?? '').slice(0, 4000);
    if (res.threadId) entry.threadId = res.threadId;
    state.outputs[id] = res.text ?? '';
    advance(id, res.branch);
  }
  save('done', { waiting_node: null, finished_at: now() });
  return runId;
}
