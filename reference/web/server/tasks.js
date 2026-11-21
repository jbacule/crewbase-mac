// Tasks: hand a job to an agent; it runs in the background and waits for you.
import { get, run, uid, now, patch } from './db.js';
import { runAgent, createThread, addMessage } from './runner.js';
import { emit } from './events.js';

const summarize = t => (t || '').replace(/[#*_`>]/g, '').replace(/\s+/g, ' ').trim().slice(0, 220);

export function createTask(agentId, prompt) {
  const id = uid();
  const threadId = createThread(agentId, prompt.slice(0, 70), 'task');
  addMessage(threadId, 'user', prompt);
  run(`INSERT INTO tasks (id, agent_id, thread_id, prompt, status, created_at, updated_at) VALUES (?, ?, ?, ?, 'waiting', ?, ?)`,
    id, agentId, threadId, prompt, now(), now());
  emit('task_changed', { id });
  runAgent({
    agentId, threadId, prompt, source: 'task',
    onStart: () => { patch('tasks', id, { status: 'working', updated_at: now() }); emit('task_changed', { id }); },
  }).then(r => {
    patch('tasks', id, {
      status: r.status === 'done' ? 'needs_you' : r.status === 'stopped' ? 'stopped' : 'failed',
      summary: summarize(r.status === 'error' ? r.error : r.text), seen: 0, updated_at: now(),
    });
    emit('task_changed', { id });
  }).catch(e => {
    patch('tasks', id, { status: 'failed', summary: e.message, updated_at: now() });
    emit('task_changed', { id });
  });
  return get('SELECT * FROM tasks WHERE id = ?', id);
}
