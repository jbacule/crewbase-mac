// Runs one agent turn by driving the provider's CLI headless, streaming output to the UI.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { get, all, run, patch, uid, now, getSetting, agentDir, ROOT, DATA_DIR } from './db.js';
import { PROVIDERS, providerConfig, binPath, detectProviders } from './providers.js';
import { APP_CATALOG, isConnected } from './apps.js';
import { emit } from './events.js';

const active = new Map(); // threadId -> { proc, runId, stopped }
const queue = [];

export const isBusy = threadId => active.has(threadId) || queue.some(q => q.threadId === threadId);
export const busyThreads = () => [...active.keys(), ...queue.map(q => q.threadId)];

export function stopThread(threadId) {
  const qi = queue.findIndex(q => q.threadId === threadId);
  if (qi >= 0) { const [job] = queue.splice(qi, 1); job.reject(new Error('Stopped')); return true; }
  const a = active.get(threadId);
  if (!a) return false;
  a.stopped = true;
  a.proc?.kill('SIGTERM');
  return true;
}

function maxConcurrent() {
  const n = Number(getSetting('maxThreads', 0));
  return n > 0 ? n : Infinity;
}

function pump() {
  while (queue.length && active.size < maxConcurrent()) {
    const job = queue.shift();
    job.onStart?.();
    execute(job).then(job.resolve, job.reject).finally(pump);
  }
}

/**
 * Queue an agent turn. Resolves with { text, status, runId } when the turn ends.
 * opts: { agentId, threadId, prompt, source, attachments, onStart }
 */
export function runAgent(opts) {
  return new Promise((resolve, reject) => {
    const job = { ...opts, resolve, reject };
    if (active.has(opts.threadId)) return reject(new Error('This chat is already running.'));
    queue.push(job);
    emit('thread_status', { threadId: opts.threadId, agentId: opts.agentId, status: 'queued' });
    pump();
  });
}

export function createThread(agentId, title = 'New chat', source = 'chat') {
  const id = uid();
  const agent = get('SELECT provider FROM agents WHERE id = ?', agentId);
  run('INSERT INTO threads (id, agent_id, title, provider, source, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    id, agentId, title, agent?.provider, source, now(), now());
  return id;
}

export function addMessage(threadId, role, content, meta = {}) {
  const id = uid();
  run('INSERT INTO messages (id, thread_id, role, content, meta, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    id, threadId, role, content, JSON.stringify(meta), now());
  run('UPDATE threads SET updated_at = ? WHERE id = ?', now(), threadId);
  return id;
}

// ---------- Skills and system prompt ----------
function assignedSkills(agentId) {
  return all(`SELECT s.* FROM skills s JOIN agent_skills a ON a.skill_id = s.id WHERE a.agent_id = ?`, agentId);
}

function syncClaudeSkills(ws, skills) {
  const dir = path.join(ws, '.claude', 'skills');
  fs.mkdirSync(dir, { recursive: true });
  const keep = new Set(skills.map(s => s.slug));
  for (const d of fs.readdirSync(dir)) if (!keep.has(d)) fs.rmSync(path.join(dir, d), { recursive: true, force: true });
  for (const s of skills) {
    fs.mkdirSync(path.join(dir, s.slug), { recursive: true });
    const front = `---\nname: ${s.slug}\ndescription: ${s.description.replace(/\n/g, ' ')}\n---\n\n`;
    fs.writeFileSync(path.join(dir, s.slug, 'SKILL.md'), s.body.startsWith('---') ? s.body : front + s.body);
  }
}

function systemPrompt(agent, ws, provider, skills) {
  const tz = getSetting('timezone', Intl.DateTimeFormat().resolvedOptions().timeZone);
  const date = new Date().toLocaleString('en-US', { timeZone: tz, dateStyle: 'full', timeStyle: 'short' });
  const mems = all('SELECT text FROM memories WHERE agent_id = ? ORDER BY created_at', agent.id);
  const parts = [
    `You are ${agent.name}${agent.title ? `, ${agent.title}` : ''}, an agent in Crewbase, a local workspace on the user's Mac.`,
    agent.description && `About you: ${agent.description}`,
    `It is ${date} (${tz}).`,
    `Your workspace folder is ${ws}. Save files you create there; the user sees them in the Library.`,
    agent.instructions && `\n## Instructions from the user\n${agent.instructions}`,
  ];
  if (mems.length) parts.push(`\n## What you remember about the user\n${mems.map(m => `- ${m.text}`).join('\n')}`);
  if (PROVIDERS[provider].apps) {
    parts.push('\nWhen the user tells you a lasting preference or fact, or asks you to remember something, call the save_memory tool.');
    const apps = APP_CATALOG.filter(a => isConnected(a.id)).map(a => a.name);
    if (apps.length) parts.push(`Connected apps you can use through your crewbase tools: ${apps.join(', ')}.`);
  }
  if (!PROVIDERS[provider].skills && skills.length) {
    parts.push(`\n## Skills\nUse the matching skill when a request fits it.\n${skills.map(s => `### ${s.name}\n${s.body}`).join('\n\n')}`);
  }
  return parts.filter(Boolean).join('\n');
}

function secretEnv() {
  const env = {};
  for (const v of all('SELECT name, value FROM vault')) {
    env[`CREWBASE_SECRET_${v.name.toUpperCase().replace(/[^A-Z0-9]+/g, '_')}`] = v.value;
  }
  return env;
}

// ---------- Execution ----------
async function execute(job) {
  await detectProviders();
  const agent = get('SELECT * FROM agents WHERE id = ?', job.agentId);
  if (!agent) throw new Error('Agent not found');
  const thread = get('SELECT * FROM threads WHERE id = ?', job.threadId);
  const provider = agent.provider;
  const P = PROVIDERS[provider];
  const cfg = providerConfig(provider);
  const model = agent.model || cfg.defaultModel;
  const ws = agentDir(agent.id);
  const skills = assignedSkills(agent.id);
  if (P.skills) syncClaudeSkills(ws, skills);

  // If the provider changed since this chat started, the CLI session can't be resumed.
  const resumeId = thread.provider === provider ? thread.session_id : null;
  if (thread.provider !== provider) patch('threads', thread.id, { provider, session_id: null });

  let prompt = job.prompt;
  if (job.attachments?.length) prompt += `\n\nAttached files (in your workspace): ${job.attachments.join(', ')}`;

  const runId = uid();
  run(`INSERT INTO runs (id, agent_id, thread_id, source, provider, model, status, skills, started_at) VALUES (?, ?, ?, ?, ?, ?, 'running', ?, ?)`,
    runId, agent.id, thread.id, job.source || 'chat', provider, model, JSON.stringify(skills.map(s => s.name)), now());
  const msgId = addMessage(thread.id, 'assistant', '', { streaming: true, steps: [], runId, model, provider });

  const state = { text: '', steps: [], sessionId: resumeId, usage: {}, cost: 0, error: null };
  const entry = { proc: null, runId, stopped: false };
  active.set(thread.id, entry);
  emit('thread_status', { threadId: thread.id, agentId: agent.id, status: 'running', messageId: msgId });

  const env = { ...process.env, ...secretEnv(), CREWBASE_AGENT_ID: agent.id, CREWBASE_DATA: DATA_DIR };
  if (cfg.apiKey && P.apiKeyEnv) env[P.apiKeyEnv] = cfg.apiKey;
  const sys = systemPrompt(agent, ws, provider, skills);

  let args;
  let parse;
  if (provider === 'claude') {
    const mcp = { mcpServers: { crewbase: { command: process.execPath, args: ['--no-warnings', path.join(ROOT, 'server', 'mcp-server.js')], env: { CREWBASE_AGENT_ID: agent.id, CREWBASE_DATA: DATA_DIR } } } };
    args = ['-p', prompt, '--output-format', 'stream-json', '--verbose', '--include-partial-messages',
      '--model', model, '--append-system-prompt', sys, '--mcp-config', JSON.stringify(mcp)];
    if (agent.effort) args.push('--effort', agent.effort);
    if (!cfg.useMySetup) args.push('--setting-sources', 'project,local', '--strict-mcp-config');
    if (agent.permission === 'full') args.push('--permission-mode', 'bypassPermissions');
    else args.push('--permission-mode', 'acceptEdits', '--allowedTools', 'mcp__crewbase', 'Read', 'Glob', 'Grep', 'WebSearch', 'WebFetch', 'Skill', 'Write', 'Edit');
    if (resumeId) args.push('--resume', resumeId);
    parse = parseClaude;
  } else if (provider === 'codex') {
    const first = !resumeId;
    const text = first ? `<instructions>\n${sys}\n</instructions>\n\n${prompt}` : prompt;
    args = ['exec'];
    if (resumeId) args.push('resume');
    args.push('--json', '--skip-git-repo-check');
    if (model && model !== 'default') args.push('-m', model);
    if (agent.effort) args.push('-c', `model_reasoning_effort="${agent.effort}"`);
    if (agent.permission === 'full') args.push('--dangerously-bypass-approvals-and-sandbox');
    else if (!resumeId) args.push('-s', 'workspace-write');
    if (!resumeId) args.push('-C', ws);
    if (resumeId) args.push(resumeId);
    args.push(text);
    parse = parseCodex;
  } else {
    // Plain-text providers: no session resume, so send recent history with the prompt.
    const hist = all(`SELECT role, content FROM messages WHERE thread_id = ? AND id != ? ORDER BY created_at DESC LIMIT 21`, thread.id, msgId)
      .reverse().slice(0, -1).map(m => `${m.role === 'user' ? 'User' : 'You'}: ${m.content}`).join('\n\n');
    const text = `${sys}\n\n${hist ? `## Conversation so far\n${hist}\n\n` : ''}## New message\n${prompt}`;
    args = provider === 'gemini'
      ? ['-p', text, ...(model !== 'default' ? ['-m', model] : []), ...(agent.permission === 'full' ? ['--yolo'] : [])]
      : ['run', text];
    parse = parsePlain;
  }

  const flush = throttle(() => {
    run('UPDATE messages SET content = ?, meta = ? WHERE id = ?', state.text, JSON.stringify({ streaming: true, steps: state.steps, runId, model, provider }), msgId);
  }, 400);
  const onDelta = t => { state.text += t; emit('delta', { threadId: thread.id, messageId: msgId, text: t }); flush(); };
  const onStep = s => { state.steps.push(s); emit('step', { threadId: thread.id, messageId: msgId, step: s }); flush(); };

  const exitCode = await new Promise(resolve => {
    const proc = spawn(binPath(provider), args, { cwd: ws, env, stdio: ['ignore', 'pipe', 'pipe'] });
    entry.proc = proc;
    let stderr = '';
    proc.stderr.on('data', d => { stderr += d; if (stderr.length > 20000) stderr = stderr.slice(-20000); });
    const rl = readline.createInterface({ input: proc.stdout });
    rl.on('line', line => { try { parse(line, state, onDelta, onStep); } catch (e) { /* ignore malformed */ } });
    proc.on('error', e => { state.error = e.message; resolve(-1); });
    proc.on('close', code => { if (code && !state.error && !entry.stopped) state.error = (stderr.trim().split('\n').slice(-4).join('\n')) || `Exited with code ${code}`; resolve(code); });
  });

  active.delete(thread.id);
  const status = entry.stopped ? 'stopped' : state.error ? 'error' : 'done';
  if (state.sessionId && state.sessionId !== resumeId) patch('threads', thread.id, { session_id: state.sessionId });
  const finalText = state.text.trim() || (status === 'stopped' ? '_Stopped._' : '');
  run('UPDATE messages SET content = ?, meta = ? WHERE id = ?', finalText,
    JSON.stringify({ steps: state.steps, runId, model, provider, status, error: state.error, durationMs: now() - get('SELECT started_at FROM runs WHERE id = ?', runId).started_at }), msgId);
  const u = state.usage;
  patch('runs', runId, {
    status, error: state.error, finished_at: now(), cost_usd: state.cost,
    input_tokens: u.input || 0, output_tokens: u.output || 0, cache_read: u.cacheRead || 0, cache_write: u.cacheWrite || 0,
  });
  run('UPDATE threads SET updated_at = ? WHERE id = ?', now(), thread.id);
  emit('thread_status', { threadId: thread.id, agentId: agent.id, status, messageId: msgId, error: state.error });
  emit('usage_changed');
  return { text: finalText, status, runId, error: state.error, exitCode };
}

// ---------- Output parsers ----------
function summarizeInput(input) {
  if (!input || typeof input !== 'object') return '';
  const v = input.command || input.file_path || input.path || input.pattern || input.query || input.url || input.description || Object.values(input).find(x => typeof x === 'string');
  return typeof v === 'string' ? v.slice(0, 140) : '';
}

function parseClaude(line, state, onDelta, onStep) {
  const ev = JSON.parse(line);
  if (ev.type === 'system' && ev.subtype === 'init') state.sessionId = ev.session_id;
  else if (ev.type === 'stream_event') {
    const e = ev.event;
    if (ev.parent_tool_use_id) return; // sub-agent chatter
    if (e.type === 'message_start' && state.text && !state.text.endsWith('\n\n')) onDelta('\n\n');
    if (e.type === 'content_block_delta' && e.delta?.type === 'text_delta') onDelta(e.delta.text);
  } else if (ev.type === 'assistant' && !ev.parent_tool_use_id) {
    for (const b of ev.message?.content || []) {
      if (b.type !== 'tool_use') continue;
      state.seenTools ??= new Set();
      if (state.seenTools.has(b.id)) continue;
      state.seenTools.add(b.id);
      onStep({ name: b.name.replace(/^mcp__crewbase__/, ''), detail: summarizeInput(b.input) });
    }
  } else if (ev.type === 'result') {
    state.cost = ev.total_cost_usd || 0;
    const u = ev.usage || {};
    state.usage = { input: (u.input_tokens || 0) + (u.cache_creation_input_tokens || 0), output: u.output_tokens || 0, cacheRead: u.cache_read_input_tokens || 0, cacheWrite: u.cache_creation_input_tokens || 0 };
    if (ev.is_error) state.error = ev.result || ev.subtype;
    if (!state.text && ev.result) onDelta(ev.result);
  }
}

function parseCodex(line, state, onDelta, onStep) {
  const ev = JSON.parse(line);
  if (ev.type === 'thread.started') state.sessionId = ev.thread_id;
  else if (ev.type === 'item.completed' || ev.type === 'item.started') {
    const it = ev.item;
    if (ev.type === 'item.completed' && it.type === 'agent_message') onDelta((state.text ? '\n\n' : '') + it.text);
    else if (ev.type === 'item.started' && it.type === 'command_execution') onStep({ name: 'Shell', detail: String(it.command).slice(0, 140) });
    else if (ev.type === 'item.completed' && it.type === 'file_change') onStep({ name: 'Edit', detail: (it.changes || []).map(c => c.path).join(', ').slice(0, 140) });
    else if (ev.type === 'item.completed' && it.type === 'web_search') onStep({ name: 'WebSearch', detail: it.query || '' });
    else if (ev.type === 'item.completed' && it.type === 'mcp_tool_call') onStep({ name: it.tool || 'tool', detail: '' });
  } else if (ev.type === 'turn.completed') {
    const u = ev.usage || {};
    state.usage = { input: (u.input_tokens || 0) - (u.cached_input_tokens || 0), output: u.output_tokens || 0, cacheRead: u.cached_input_tokens || 0, cacheWrite: u.cache_write_input_tokens || 0 };
  } else if (ev.type === 'turn.failed' || ev.type === 'error') {
    state.error = ev.error?.message || ev.message || 'Codex error';
  }
}

const ANSI = /\x1b\[[0-9;?]*[A-Za-z]/g;
function parsePlain(line, state, onDelta) {
  onDelta((state.text ? '\n' : '') + line.replace(ANSI, ''));
}

function throttle(fn, ms) {
  let t = null;
  return () => { if (!t) t = setTimeout(() => { t = null; fn(); }, ms); };
}
