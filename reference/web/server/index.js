// Crewbase local server. Binds to 127.0.0.1 only.
import express from 'express';
import multer from 'multer';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { db, all, get, run, uid, now, patch, getSetting, setSetting, agentDir, ROOT, DATA_DIR } from './db.js';
import { sseHandler, emit } from './events.js';
import { listProviders, detectProviders, saveProviderConfig, PROVIDERS } from './providers.js';
import { runAgent, createThread, addMessage, stopThread, busyThreads, isBusy } from './runner.js';
import { createTask } from './tasks.js';
import { nextRun, occurrences, runRoutine, startScheduler } from './scheduler.js';
import { runWorkflow } from './workflows.js';
import { APP_CATALOG, appConfig, saveApp, removeApp, verifyApp, gmailAuthUrl, gmailExchange, isConnected } from './apps.js';
import { SKILL_CATALOG, AGENT_CATALOG } from './catalog.js';

const PORT = Number(process.env.PORT || 4317);
const app = express();
app.use(express.json({ limit: '5mb' }));

const wrap = fn => (req, res) => Promise.resolve(fn(req, res)).catch(e => res.status(400).json({ error: e.message }));
const agentsRoot = path.join(DATA_DIR, 'agents');

// ---------- Seed ----------
function seed() {
  if (!get('SELECT id FROM agents LIMIT 1')) {
    run(`INSERT INTO agents (id, name, title, description, avatar, color, provider, model, effort, created_at, updated_at)
         VALUES (?, 'Assistant', '', 'General-purpose assistant', '🤖', '#2dd4bf', 'claude', 'claude-sonnet-5-5', 'medium', ?, ?)`, uid(), now(), now());
  }
}
seed();

app.get('/api/events', sseHandler);

// ---------- Bootstrap & settings ----------
app.get('/api/bootstrap', wrap(async (req, res) => {
  res.json({
    agents: all("SELECT * FROM agents WHERE name != '__provider_test__' ORDER BY created_at"),
    providers: await listProviders(),
    settings: allSettings(),
    busy: busyThreads(),
  });
}));

function allSettings() {
  return {
    serverName: getSetting('serverName', 'My Crewbase'),
    defaultProvider: getSetting('defaultProvider', 'claude'),
    timezone: getSetting('timezone', Intl.DateTimeFormat().resolvedOptions().timeZone),
    maxThreads: getSetting('maxThreads', 0),
    memoriesPerAgent: getSetting('memoriesPerAgent', 256),
  };
}
app.get('/api/settings', (req, res) => res.json(allSettings()));
app.patch('/api/settings', wrap((req, res) => {
  for (const [k, v] of Object.entries(req.body)) if (k in allSettings()) setSetting(k, v);
  res.json(allSettings());
}));

// ---------- Agents ----------
app.get('/api/agents', (req, res) => res.json(all("SELECT * FROM agents WHERE name != '__provider_test__' ORDER BY created_at")));
const AGENT_FIELDS = ['name', 'title', 'description', 'avatar', 'color', 'provider', 'model', 'effort', 'instructions', 'permission'];
app.post('/api/agents', wrap((req, res) => {
  const provider = req.body.provider || getSetting('defaultProvider', 'claude');
  const a = {
    id: uid(), name: req.body.name || 'New agent', title: '', description: '', avatar: '🤖', color: '#2dd4bf',
    provider, model: PROVIDERS[provider].defaultModel, effort: PROVIDERS[provider].efforts.length ? 'medium' : null,
    instructions: '', permission: 'standard', created_at: now(), updated_at: now(),
  };
  for (const k of AGENT_FIELDS) if (req.body[k] !== undefined) a[k] = req.body[k];
  db.prepare(`INSERT INTO agents (${Object.keys(a).join(',')}) VALUES (${Object.keys(a).map(() => '?').join(',')})`).run(...Object.values(a));
  emit('agents_changed');
  res.json(a);
}));
app.patch('/api/agents/:id', wrap((req, res) => {
  const f = {};
  for (const k of AGENT_FIELDS) if (req.body[k] !== undefined) f[k] = req.body[k];
  if (f.provider && !f.model) { f.model = PROVIDERS[f.provider].defaultModel; f.effort = PROVIDERS[f.provider].efforts.length ? 'medium' : null; }
  patch('agents', req.params.id, { ...f, updated_at: now() });
  emit('agents_changed');
  res.json(get('SELECT * FROM agents WHERE id = ?', req.params.id));
}));
app.delete('/api/agents/:id', wrap((req, res) => {
  for (const t of all('SELECT id FROM threads WHERE agent_id = ?', req.params.id)) stopThread(t.id);
  run('DELETE FROM agents WHERE id = ?', req.params.id);
  fs.rmSync(path.join(agentsRoot, req.params.id), { recursive: true, force: true });
  emit('agents_changed');
  res.json({ ok: true });
}));

// ---------- Threads & chat ----------
app.get('/api/agents/:id/threads', (req, res) =>
  res.json(all(`SELECT t.*, (SELECT content FROM messages m WHERE m.thread_id = t.id ORDER BY created_at DESC LIMIT 1) AS last
                FROM threads t WHERE agent_id = ? ORDER BY updated_at DESC`, req.params.id)));
app.post('/api/agents/:id/threads', wrap((req, res) => res.json({ id: createThread(req.params.id, req.body.title || 'New chat') })));
app.get('/api/threads/:id', wrap((req, res) => {
  const thread = get('SELECT * FROM threads WHERE id = ?', req.params.id);
  if (!thread) throw new Error('Chat not found');
  const messages = all('SELECT * FROM messages WHERE thread_id = ? ORDER BY created_at', req.params.id).map(m => ({ ...m, meta: JSON.parse(m.meta) }));
  res.json({ thread, messages, busy: isBusy(thread.id) });
}));
app.patch('/api/threads/:id', wrap((req, res) => { patch('threads', req.params.id, { title: req.body.title }); res.json({ ok: true }); }));
app.delete('/api/threads/:id', wrap((req, res) => { stopThread(req.params.id); run('DELETE FROM threads WHERE id = ?', req.params.id); res.json({ ok: true }); }));
app.post('/api/threads/:id/messages', wrap((req, res) => {
  const thread = get('SELECT * FROM threads WHERE id = ?', req.params.id);
  if (!thread) throw new Error('Chat not found');
  const text = String(req.body.text || '').trim();
  if (!text) throw new Error('Message is empty');
  const count = get('SELECT COUNT(*) AS n FROM messages WHERE thread_id = ?', thread.id).n;
  if (!count && thread.title === 'New chat') patch('threads', thread.id, { title: text.slice(0, 60) });
  addMessage(thread.id, 'user', text, { attachments: req.body.attachments || [] });
  runAgent({ agentId: thread.agent_id, threadId: thread.id, prompt: text, attachments: req.body.attachments, source: 'chat' }).catch(() => {});
  res.json({ ok: true });
}));
app.post('/api/threads/:id/stop', (req, res) => res.json({ ok: stopThread(req.params.id) }));
app.get('/api/search', (req, res) => {
  const q = `%${req.query.q || ''}%`;
  res.json(all(`SELECT DISTINCT t.id, t.title, t.agent_id, t.updated_at FROM threads t LEFT JOIN messages m ON m.thread_id = t.id
                WHERE t.title LIKE ? OR m.content LIKE ? ORDER BY t.updated_at DESC LIMIT 40`, q, q));
});

const upload = multer({
  storage: multer.diskStorage({
    destination: (req, file, cb) => { const d = path.join(agentDir(req.params.id), 'uploads'); fs.mkdirSync(d, { recursive: true }); cb(null, d); },
    filename: (req, file, cb) => cb(null, `${Date.now()}-${file.originalname.replace(/[^\w.\- ]+/g, '_')}`),
  }),
  limits: { fileSize: 50 * 1024 * 1024 },
});
app.post('/api/agents/:id/upload', upload.array('files', 10), (req, res) => {
  emit('library_changed');
  res.json({ files: req.files.map(f => `uploads/${f.filename}`) });
});

// ---------- Tasks ----------
app.get('/api/tasks', (req, res) => res.json(all(`SELECT t.*, a.name AS agent_name, a.avatar, a.color FROM tasks t JOIN agents a ON a.id = t.agent_id ORDER BY t.created_at DESC LIMIT 200`)));
app.post('/api/tasks', wrap((req, res) => res.json(createTask(req.body.agentId, String(req.body.prompt || '').trim() || (() => { throw new Error('Describe the task'); })()))));
app.post('/api/tasks/:id/seen', wrap((req, res) => {
  const t = get('SELECT * FROM tasks WHERE id = ?', req.params.id);
  if (t?.status === 'needs_you') patch('tasks', t.id, { status: 'done', seen: 1, updated_at: now() });
  emit('task_changed', { id: req.params.id });
  res.json({ ok: true });
}));
app.delete('/api/tasks/:id', wrap((req, res) => {
  const t = get('SELECT * FROM tasks WHERE id = ?', req.params.id);
  if (t) stopThread(t.thread_id);
  run('DELETE FROM tasks WHERE id = ?', req.params.id);
  emit('task_changed', { id: req.params.id });
  res.json({ ok: true });
}));

// ---------- Routines ----------
app.get('/api/routines', (req, res) => {
  const from = Number(req.query.from) || Date.now() - 31 * 864e5;
  const to = Number(req.query.to) || Date.now() + 31 * 864e5;
  const routines = all(`SELECT r.*, a.name AS agent_name, a.avatar, a.color FROM routines r JOIN agents a ON a.id = r.agent_id ORDER BY r.created_at`)
    .map(r => ({ ...r, upcoming: r.active ? occurrences(r, Math.max(from, Date.now()), to) : [] }));
  const runs = all(`SELECT rr.*, r.name, r.agent_id FROM routine_runs rr JOIN routines r ON r.id = rr.routine_id WHERE rr.at BETWEEN ? AND ? ORDER BY rr.at`, from, to);
  res.json({ routines, runs });
});
const ROUTINE_FIELDS = ['agent_id', 'name', 'instruction', 'freq', 'weekday', 'monthday', 'time', 'active', 'silent_token'];
app.post('/api/routines', wrap((req, res) => {
  const r = { id: uid(), name: 'New routine', instruction: '', freq: 'daily', weekday: 1, monthday: 1, time: '09:00', active: 1, silent_token: 1, created_at: now() };
  for (const k of ROUTINE_FIELDS) if (req.body[k] !== undefined) r[k] = req.body[k];
  if (!r.agent_id) throw new Error('Pick an agent');
  r.next_run = nextRun(r);
  db.prepare(`INSERT INTO routines (${Object.keys(r).join(',')}) VALUES (${Object.keys(r).map(() => '?').join(',')})`).run(...Object.values(r));
  emit('routine_changed');
  res.json(r);
}));
app.patch('/api/routines/:id', wrap((req, res) => {
  const f = {};
  for (const k of ROUTINE_FIELDS) if (req.body[k] !== undefined) f[k] = typeof req.body[k] === 'boolean' ? Number(req.body[k]) : req.body[k];
  patch('routines', req.params.id, f);
  const r = get('SELECT * FROM routines WHERE id = ?', req.params.id);
  patch('routines', r.id, { next_run: nextRun(r) });
  emit('routine_changed');
  res.json(r);
}));
app.delete('/api/routines/:id', wrap((req, res) => { run('DELETE FROM routines WHERE id = ?', req.params.id); emit('routine_changed'); res.json({ ok: true }); }));
app.post('/api/routines/:id/run', wrap((req, res) => { runRoutine(req.params.id, true).catch(() => {}); res.json({ ok: true }); }));

// ---------- Memories ----------
app.get('/api/agents/:id/memories', (req, res) => res.json(all('SELECT * FROM memories WHERE agent_id = ? ORDER BY created_at DESC', req.params.id)));
app.post('/api/agents/:id/memories', wrap((req, res) => {
  run('INSERT INTO memories (id, agent_id, text, created_at) VALUES (?, ?, ?, ?)', uid(), req.params.id, req.body.text, now());
  res.json({ ok: true });
}));
app.delete('/api/memories/:id', (req, res) => { run('DELETE FROM memories WHERE id = ?', req.params.id); res.json({ ok: true }); });

// ---------- Skills ----------
app.get('/api/skills', (req, res) => {
  const installed = all(`SELECT s.*, (SELECT COUNT(*) FROM agent_skills a WHERE a.skill_id = s.id) AS agents FROM skills s ORDER BY s.created_at`);
  const have = new Set(installed.map(s => s.slug));
  res.json({ installed, catalog: SKILL_CATALOG.map(s => ({ ...s, installed: have.has(s.slug) })) });
});
const slugify = s => String(s).toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 60) || `skill-${Date.now()}`;
function insertSkill({ slug, name, description, body, category = 'Custom', source = 'custom' }) {
  slug = slugify(slug || name);
  const ex = get('SELECT * FROM skills WHERE slug = ?', slug);
  if (ex) return ex;
  const s = { id: uid(), slug, name, description: description || '', body: body || '', category, source, created_at: now() };
  db.prepare(`INSERT INTO skills (${Object.keys(s).join(',')}) VALUES (${Object.keys(s).map(() => '?').join(',')})`).run(...Object.values(s));
  return s;
}
app.post('/api/skills', wrap((req, res) => {
  if (!req.body.name) throw new Error('Name the skill');
  res.json(insertSkill(req.body));
}));
app.patch('/api/skills/:id', wrap((req, res) => {
  const f = {};
  for (const k of ['name', 'description', 'body']) if (req.body[k] !== undefined) f[k] = req.body[k];
  patch('skills', req.params.id, f);
  res.json(get('SELECT * FROM skills WHERE id = ?', req.params.id));
}));
app.post('/api/skills/install', wrap((req, res) => {
  const c = SKILL_CATALOG.find(s => s.slug === req.body.slug);
  if (!c) throw new Error('Unknown skill');
  const s = insertSkill({ ...c, source: 'marketplace' });
  if (req.body.agentId) run('INSERT OR IGNORE INTO agent_skills (agent_id, skill_id) VALUES (?, ?)', req.body.agentId, s.id);
  res.json(s);
}));
app.post('/api/skills/import', wrap(async (req, res) => {
  let url = String(req.body.url || '').trim();
  if (!/^https:\/\/(github\.com|raw\.githubusercontent\.com)\//.test(url)) throw new Error('Paste a github.com link to a SKILL.md file or skill folder');
  if (url.includes('github.com/') && !url.includes('raw.githubusercontent')) {
    url = url.replace('https://github.com/', 'https://raw.githubusercontent.com/').replace(/\/(blob|tree)\//, '/');
  }
  if (!url.endsWith('.md')) url = url.replace(/\/$/, '') + '/SKILL.md';
  const r = await fetch(url);
  if (!r.ok) throw new Error(`Could not fetch ${url} (${r.status})`);
  const body = await r.text();
  const fm = body.match(/^---\n([\s\S]*?)\n---/);
  const meta = Object.fromEntries((fm?.[1] || '').split('\n').map(l => l.split(/:\s*/)).filter(p => p.length >= 2).map(([k, ...v]) => [k.trim(), v.join(': ').trim()]));
  const name = meta.name || url.split('/').slice(-2, -1)[0];
  res.json(insertSkill({ slug: name, name, description: meta.description || '', body, source: 'github' }));
}));
app.delete('/api/skills/:id', (req, res) => { run('DELETE FROM skills WHERE id = ?', req.params.id); res.json({ ok: true }); });
app.get('/api/agents/:id/skills', (req, res) => res.json(all('SELECT skill_id FROM agent_skills WHERE agent_id = ?', req.params.id).map(r => r.skill_id)));
app.put('/api/agents/:id/skills', wrap((req, res) => {
  run('DELETE FROM agent_skills WHERE agent_id = ?', req.params.id);
  for (const sid of req.body.skillIds || []) run('INSERT OR IGNORE INTO agent_skills (agent_id, skill_id) VALUES (?, ?)', req.params.id, sid);
  res.json({ ok: true });
}));

// ---------- Marketplace agents ----------
app.get('/api/catalog/agents', (req, res) => res.json(AGENT_CATALOG.map(a => ({ ...a, skillNames: a.skills.map(s => SKILL_CATALOG.find(c => c.slug === s)?.name) }))));
app.post('/api/catalog/agents/:key/add', wrap((req, res) => {
  const t = AGENT_CATALOG.find(a => a.key === req.params.key);
  if (!t) throw new Error('Unknown agent');
  const provider = getSetting('defaultProvider', 'claude');
  const id = uid();
  run(`INSERT INTO agents (id, name, title, description, avatar, color, provider, model, effort, instructions, permission, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'standard', ?, ?)`,
    id, t.name, t.title, t.description, t.avatar, t.color, provider, PROVIDERS[provider].defaultModel, PROVIDERS[provider].efforts.length ? 'medium' : null, t.instructions, now(), now());
  for (const slug of t.skills) {
    const s = insertSkill({ ...SKILL_CATALOG.find(c => c.slug === slug), source: 'marketplace' });
    run('INSERT OR IGNORE INTO agent_skills (agent_id, skill_id) VALUES (?, ?)', id, s.id);
  }
  emit('agents_changed');
  res.json(get('SELECT * FROM agents WHERE id = ?', id));
}));

// ---------- Apps ----------
const gmailRedirect = () => `http://localhost:${PORT}/api/apps/gmail/callback`;
app.get('/api/apps', (req, res) => res.json(APP_CATALOG.map(a => {
  const c = appConfig(a.id);
  return { ...a, connected: isConnected(a.id), account: c?.account || null, pending: !!c && !isConnected(a.id), redirectUri: a.id === 'gmail' ? gmailRedirect() : undefined };
})));
app.post('/api/apps/:id/connect', wrap(async (req, res) => {
  const id = req.params.id;
  if (id === 'gmail') {
    const { clientId, clientSecret } = req.body;
    if (!clientId || !clientSecret) throw new Error('Paste the client ID and secret');
    saveApp('gmail', { clientId, clientSecret }, null);
    return res.json({ next: '/api/apps/gmail/start' });
  }
  const config = { token: String(req.body.token || '').trim() };
  if (!config.token) throw new Error('Paste a token');
  const account = await verifyApp(id, config);
  saveApp(id, config, account);
  emit('apps_changed');
  res.json({ ok: true, account });
}));
const oauthStates = new Set();
app.get('/api/apps/gmail/start', (req, res) => {
  const c = appConfig('gmail');
  if (!c) return res.status(400).send('Add the client ID and secret first.');
  const state = crypto.randomBytes(16).toString('hex');
  oauthStates.add(state);
  res.redirect(gmailAuthUrl(c.config.clientId, gmailRedirect(), state));
});
app.get('/api/apps/gmail/callback', wrap(async (req, res) => {
  if (!oauthStates.delete(String(req.query.state))) throw new Error('Sign-in expired. Try connecting again.');
  if (req.query.error) throw new Error(String(req.query.error));
  const c = appConfig('gmail');
  const cfg = await gmailExchange(String(req.query.code), c.config, gmailRedirect());
  saveApp('gmail', cfg, cfg.email);
  emit('apps_changed');
  res.send('<html><body style="font-family:system-ui;background:#111;color:#eee;display:grid;place-items:center;height:100vh"><div>Gmail connected. You can close this tab.<script>setTimeout(()=>window.close(),1500)</script></div></body></html>');
}));
app.delete('/api/apps/:id', (req, res) => { removeApp(req.params.id); emit('apps_changed'); res.json({ ok: true }); });

// ---------- Providers ----------
app.get('/api/providers', wrap(async (req, res) => {
  if (req.query.refresh) await detectProviders(true);
  const usage = Object.fromEntries(all('SELECT provider, COUNT(*) AS n FROM agents GROUP BY provider').map(r => [r.provider, r.n]));
  res.json((await listProviders()).map(p => ({ ...p, agentsUsing: usage[p.id] || 0 })));
}));
app.patch('/api/providers/:id', wrap((req, res) => {
  if (!PROVIDERS[req.params.id]) throw new Error('Unknown provider');
  const f = {};
  for (const k of ['apiKey', 'useMySetup', 'hiddenModels', 'defaultModel']) if (req.body[k] !== undefined) f[k] = req.body[k];
  saveProviderConfig(req.params.id, f);
  res.json({ ok: true });
}));
app.post('/api/providers/:id/test', wrap(async (req, res) => {
  const id = req.params.id;
  let tester = get(`SELECT id FROM agents WHERE name = '__provider_test__'`);
  const tid = tester?.id || uid();
  if (!tester) run(`INSERT INTO agents (id, name, provider, model, permission, created_at, updated_at) VALUES (?, '__provider_test__', ?, ?, 'standard', ?, ?)`, tid, id, PROVIDERS[id].defaultModel, now(), now());
  else patch('agents', tid, { provider: id, model: PROVIDERS[id].defaultModel, effort: null });
  const threadId = createThread(tid, 'Provider test', 'test');
  const r = await runAgent({ agentId: tid, threadId, prompt: 'Reply with exactly: OK', source: 'test' });
  run('DELETE FROM agents WHERE id = ?', tid);
  fs.rmSync(path.join(agentsRoot, tid), { recursive: true, force: true });
  res.json({ ok: r.status === 'done', reply: r.text.slice(0, 200), error: r.error });
}));

// ---------- Vault ----------
app.get('/api/vault', (req, res) => res.json(all('SELECT id, name, kind, created_at FROM vault ORDER BY created_at')));
app.post('/api/vault', wrap((req, res) => {
  const name = String(req.body.name || '').trim();
  if (!name || !req.body.value) throw new Error('Name and value are required');
  run('INSERT INTO vault (id, name, kind, value, created_at) VALUES (?, ?, ?, ?, ?)', uid(), name, req.body.kind || 'api_key', req.body.value, now());
  res.json({ ok: true });
}));
app.delete('/api/vault/:id', (req, res) => { run('DELETE FROM vault WHERE id = ?', req.params.id); res.json({ ok: true }); });

// ---------- Usage ----------
app.get('/api/usage', (req, res) => {
  const days = Number(req.query.days) || 30;
  const since = Date.now() - days * 864e5;
  const agentFilter = req.query.agent ? 'AND r.agent_id = ?' : '';
  const params = req.query.agent ? [since, req.query.agent] : [since];
  const rows = all(`SELECT r.*, a.name AS agent_name FROM runs r LEFT JOIN agents a ON a.id = r.agent_id
                    WHERE r.started_at >= ? AND r.source != 'test' ${agentFilter} ORDER BY r.started_at`, ...params);
  const sum = (arr, k) => arr.reduce((s, r) => s + (r[k] || 0), 0);
  const group = keyFn => {
    const m = new Map();
    for (const r of rows) for (const k of [].concat(keyFn(r))) {
      const g = m.get(k) || { key: k, cost: 0, tokens: 0, runs: 0 };
      g.cost += r.cost_usd || 0; g.tokens += (r.input_tokens || 0) + (r.output_tokens || 0); g.runs += 1;
      m.set(k, g);
    }
    return [...m.values()].sort((a, b) => b.cost - a.cost || b.tokens - a.tokens);
  };
  const dayKey = r => new Date(r.started_at).toISOString().slice(0, 10);
  const daily = [];
  for (let i = days - 1; i >= 0; i--) {
    const k = new Date(Date.now() - i * 864e5).toISOString().slice(0, 10);
    const dr = rows.filter(r => dayKey(r) === k);
    daily.push({ day: k, cost: sum(dr, 'cost_usd'), tokens: sum(dr, 'input_tokens') + sum(dr, 'output_tokens') });
  }
  res.json({
    totals: {
      cost: sum(rows, 'cost_usd'), runs: rows.length,
      input: sum(rows, 'input_tokens'), output: sum(rows, 'output_tokens'),
      cacheRead: sum(rows, 'cache_read'), cacheWrite: sum(rows, 'cache_write'),
      unpricedRuns: rows.filter(r => r.provider !== 'claude').length,
    },
    byProvider: group(r => r.provider),
    daily,
    breakdown: {
      model: group(r => r.model || 'default'),
      agent: group(r => r.agent_name || (r.source === 'workflow' ? 'Workflow LLM steps' : 'Deleted agent')),
      day: group(dayKey).sort((a, b) => b.key.localeCompare(a.key)),
      skill: group(r => { const s = JSON.parse(r.skills || '[]'); return s.length ? s : ['No skill']; }),
      source: group(r => r.source),
    },
  });
});

// ---------- Library ----------
function walk(dir, base, out, agent) {
  if (!fs.existsSync(dir)) return;
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.name.startsWith('.')) continue;
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, base, out, agent);
    else {
      const st = fs.statSync(p);
      out.push({ path: path.relative(agentsRoot, p), name: e.name, folder: path.relative(base, dir) || '', size: st.size, mtime: st.mtimeMs, agentId: agent.id, agentName: agent.name });
    }
  }
}
app.get('/api/library', (req, res) => {
  const out = [];
  for (const a of all('SELECT id, name FROM agents')) walk(path.join(agentsRoot, a.id, 'workspace'), path.join(agentsRoot, a.id, 'workspace'), out, a);
  res.json(out.sort((a, b) => b.mtime - a.mtime));
});
function libPath(rel) {
  const p = path.resolve(agentsRoot, String(rel || ''));
  if (!p.startsWith(agentsRoot + path.sep)) throw new Error('Bad path');
  return p;
}
app.get('/api/library/file', wrap((req, res) => {
  const p = libPath(req.query.path);
  if (req.query.download) res.download(p); else res.sendFile(p);
}));
app.delete('/api/library/file', wrap((req, res) => { fs.rmSync(libPath(req.query.path)); emit('library_changed'); res.json({ ok: true }); }));

// ---------- Workflows ----------
app.get('/api/workflows', (req, res) => res.json(all(`SELECT w.id, w.name, w.updated_at, w.next_run,
  (SELECT status FROM workflow_runs r WHERE r.workflow_id = w.id ORDER BY started_at DESC LIMIT 1) AS last_status FROM workflows w ORDER BY updated_at DESC`)));
app.post('/api/workflows', wrap((req, res) => {
  const id = uid();
  run('INSERT INTO workflows (id, name, graph, created_at, updated_at) VALUES (?, ?, ?, ?, ?)', id, req.body.name || 'Untitled workflow', JSON.stringify({ nodes: [], edges: [] }), now(), now());
  res.json({ id });
}));
app.get('/api/workflows/:id', wrap((req, res) => {
  const w = get('SELECT * FROM workflows WHERE id = ?', req.params.id);
  if (!w) throw new Error('Workflow not found');
  res.json({ ...w, graph: JSON.parse(w.graph), webhook: `http://localhost:${PORT}/api/hooks/workflows/${w.id}` });
}));
app.put('/api/workflows/:id', wrap((req, res) => {
  const f = { updated_at: now() };
  if (req.body.name !== undefined) f.name = req.body.name;
  if (req.body.graph) { f.graph = JSON.stringify(req.body.graph); f.next_run = null; }
  patch('workflows', req.params.id, f);
  res.json({ ok: true });
}));
app.delete('/api/workflows/:id', (req, res) => { run('DELETE FROM workflows WHERE id = ?', req.params.id); res.json({ ok: true }); });
app.post('/api/workflows/:id/run', wrap((req, res) => {
  runWorkflow(req.params.id, 'manual', req.body.input || '').catch(e => emit('workflow_error', { workflowId: req.params.id, error: e.message }));
  res.json({ ok: true });
}));
app.get('/api/workflows/:id/runs', (req, res) => res.json(all('SELECT * FROM workflow_runs WHERE workflow_id = ? ORDER BY started_at DESC LIMIT 20', req.params.id).map(r => ({ ...r, log: JSON.parse(r.log), state: undefined }))));
app.post('/api/workflow-runs/:id/approve', wrap((req, res) => {
  const r = get('SELECT * FROM workflow_runs WHERE id = ?', req.params.id);
  if (!r || r.status !== 'waiting_approval') throw new Error('Nothing to approve');
  runWorkflow(r.workflow_id, r.trigger, '', { runId: r.id, nodeId: r.waiting_node, approved: !!req.body.approved }).catch(() => {});
  res.json({ ok: true });
}));
app.post('/api/hooks/workflows/:id', wrap((req, res) => {
  const w = get('SELECT * FROM workflows WHERE id = ?', req.params.id);
  if (!w) throw new Error('Workflow not found');
  const trig = JSON.parse(w.graph).nodes.find(n => n.type === 'trigger');
  if (trig?.data?.kind !== 'webhook') throw new Error('This workflow does not have a webhook trigger');
  runWorkflow(w.id, 'webhook', req.body).catch(() => {});
  res.json({ ok: true });
}));

// ---------- Static UI ----------
const dist = path.join(ROOT, 'web', 'dist');
if (fs.existsSync(dist) && !process.argv.includes('--dev')) {
  app.use(express.static(dist));
  app.get(/^\/(?!api\/).*/, (req, res) => res.sendFile(path.join(dist, 'index.html')));
}

startScheduler(runWorkflow);
detectProviders();
app.listen(PORT, '127.0.0.1', () => console.log(`Crewbase running at http://localhost:${PORT}`));
