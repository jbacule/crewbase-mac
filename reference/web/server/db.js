// SQLite storage, using Node's built-in driver. One file: data/crewbase.db
import { DatabaseSync } from 'node:sqlite';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const DATA_DIR = process.env.CREWBASE_DATA || path.join(ROOT, 'data');
fs.mkdirSync(DATA_DIR, { recursive: true });

const DB_PATH = path.join(DATA_DIR, 'crewbase.db');
export const db = new DatabaseSync(DB_PATH);
try { fs.chmodSync(DB_PATH, 0o600); } catch {}
db.exec('PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 5000; PRAGMA foreign_keys = ON;');

db.exec(`
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS agents (
  id TEXT PRIMARY KEY, name TEXT NOT NULL, title TEXT DEFAULT '', description TEXT DEFAULT '',
  avatar TEXT DEFAULT '🤖', color TEXT DEFAULT '#2dd4bf',
  provider TEXT NOT NULL DEFAULT 'claude', model TEXT, effort TEXT DEFAULT 'medium',
  instructions TEXT DEFAULT '', permission TEXT DEFAULT 'standard',
  created_at INTEGER, updated_at INTEGER
);
CREATE TABLE IF NOT EXISTS threads (
  id TEXT PRIMARY KEY, agent_id TEXT NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
  title TEXT DEFAULT 'New chat', provider TEXT, session_id TEXT, source TEXT DEFAULT 'chat',
  created_at INTEGER, updated_at INTEGER
);
CREATE TABLE IF NOT EXISTS messages (
  id TEXT PRIMARY KEY, thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
  role TEXT NOT NULL, content TEXT DEFAULT '', meta TEXT DEFAULT '{}', created_at INTEGER
);
CREATE TABLE IF NOT EXISTS runs (
  id TEXT PRIMARY KEY, agent_id TEXT, thread_id TEXT, source TEXT, provider TEXT, model TEXT,
  status TEXT, error TEXT, cost_usd REAL DEFAULT 0, cost_estimated INTEGER DEFAULT 0,
  input_tokens INTEGER DEFAULT 0, output_tokens INTEGER DEFAULT 0,
  cache_read INTEGER DEFAULT 0, cache_write INTEGER DEFAULT 0, skills TEXT DEFAULT '[]',
  started_at INTEGER, finished_at INTEGER
);
CREATE TABLE IF NOT EXISTS tasks (
  id TEXT PRIMARY KEY, agent_id TEXT REFERENCES agents(id) ON DELETE CASCADE, thread_id TEXT,
  prompt TEXT, status TEXT, summary TEXT DEFAULT '', seen INTEGER DEFAULT 0,
  created_at INTEGER, updated_at INTEGER
);
CREATE TABLE IF NOT EXISTS routines (
  id TEXT PRIMARY KEY, agent_id TEXT REFERENCES agents(id) ON DELETE CASCADE, name TEXT,
  instruction TEXT, freq TEXT DEFAULT 'daily', weekday INTEGER DEFAULT 1, monthday INTEGER DEFAULT 1,
  time TEXT DEFAULT '09:00', active INTEGER DEFAULT 1, silent_token INTEGER DEFAULT 1,
  next_run INTEGER, last_run INTEGER, created_at INTEGER
);
CREATE TABLE IF NOT EXISTS routine_runs (
  id TEXT PRIMARY KEY, routine_id TEXT REFERENCES routines(id) ON DELETE CASCADE,
  thread_id TEXT, status TEXT, note TEXT, at INTEGER
);
CREATE TABLE IF NOT EXISTS memories (
  id TEXT PRIMARY KEY, agent_id TEXT REFERENCES agents(id) ON DELETE CASCADE, text TEXT, created_at INTEGER
);
CREATE TABLE IF NOT EXISTS skills (
  id TEXT PRIMARY KEY, slug TEXT UNIQUE, name TEXT, description TEXT, body TEXT,
  category TEXT DEFAULT 'Custom', source TEXT DEFAULT 'custom', created_at INTEGER
);
CREATE TABLE IF NOT EXISTS agent_skills (
  agent_id TEXT REFERENCES agents(id) ON DELETE CASCADE, skill_id TEXT REFERENCES skills(id) ON DELETE CASCADE,
  PRIMARY KEY (agent_id, skill_id)
);
CREATE TABLE IF NOT EXISTS apps (id TEXT PRIMARY KEY, config TEXT DEFAULT '{}', account TEXT, connected_at INTEGER);
CREATE TABLE IF NOT EXISTS vault (id TEXT PRIMARY KEY, name TEXT UNIQUE, kind TEXT, value TEXT, created_at INTEGER);
CREATE TABLE IF NOT EXISTS workflows (id TEXT PRIMARY KEY, name TEXT, graph TEXT DEFAULT '{"nodes":[],"edges":[]}', next_run INTEGER, created_at INTEGER, updated_at INTEGER);
CREATE TABLE IF NOT EXISTS workflow_runs (
  id TEXT PRIMARY KEY, workflow_id TEXT REFERENCES workflows(id) ON DELETE CASCADE, status TEXT,
  trigger TEXT, log TEXT DEFAULT '[]', waiting_node TEXT, state TEXT DEFAULT '{}', started_at INTEGER, finished_at INTEGER
);
`);

export const now = () => Date.now();
export const uid = () => crypto.randomUUID();

export const all = (sql, ...p) => db.prepare(sql).all(...p);
export const get = (sql, ...p) => db.prepare(sql).get(...p);
export const run = (sql, ...p) => db.prepare(sql).run(...p);

export function getSetting(key, fallback) {
  const r = get('SELECT value FROM settings WHERE key = ?', key);
  if (!r) return fallback;
  try { return JSON.parse(r.value); } catch { return r.value; }
}
export function setSetting(key, value) {
  run('INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', key, JSON.stringify(value));
}

// Insert / update helper for simple rows.
export function upsert(table, row) {
  const keys = Object.keys(row);
  const cols = keys.join(', ');
  const qs = keys.map(() => '?').join(', ');
  const upd = keys.filter(k => k !== 'id').map(k => `${k} = excluded.${k}`).join(', ');
  run(`INSERT INTO ${table} (${cols}) VALUES (${qs}) ON CONFLICT(id) DO UPDATE SET ${upd}`, ...keys.map(k => row[k] ?? null));
  return row;
}
export function patch(table, id, fields) {
  const keys = Object.keys(fields);
  if (!keys.length) return;
  run(`UPDATE ${table} SET ${keys.map(k => `${k} = ?`).join(', ')} WHERE id = ?`, ...keys.map(k => fields[k] ?? null), id);
}

export function agentDir(agentId) {
  const dir = path.join(DATA_DIR, 'agents', agentId, 'workspace');
  fs.mkdirSync(dir, { recursive: true });
  return dir;
}
