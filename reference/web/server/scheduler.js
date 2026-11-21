// Routines (agent jobs on a timer) and scheduled workflow triggers.
import { all, get, run, uid, now, patch } from './db.js';
import { runAgent, createThread, addMessage } from './runner.js';
import { emit } from './events.js';

const SILENT = '[[no-update]]';

/** Next time after `from` for a schedule. freq: hourly | daily | weekdays | weekly | monthly. */
export function nextRun({ freq = 'daily', time = '09:00', weekday = 1, monthday = 1 }, from = Date.now()) {
  const [h, m] = String(time).split(':').map(Number);
  const d = new Date(from);
  d.setSeconds(0, 0);
  if (freq === 'hourly') {
    d.setMinutes(m || 0);
    if (d.getTime() <= from) d.setHours(d.getHours() + 1);
    return d.getTime();
  }
  d.setHours(h || 0, m || 0);
  for (let i = 0; i < 400; i++) {
    const t = d.getTime();
    const ok = t > from && (
      freq === 'daily' ||
      (freq === 'weekdays' && d.getDay() >= 1 && d.getDay() <= 5) ||
      (freq === 'weekly' && d.getDay() === Number(weekday)) ||
      (freq === 'monthly' && d.getDate() === Number(monthday)));
    if (ok) return t;
    d.setDate(d.getDate() + 1);
  }
  return null;
}

/** All occurrences between two times, for the calendar view. */
export function occurrences(sched, start, end, limit = 200) {
  const out = [];
  let t = start - 1;
  while (out.length < limit) {
    t = nextRun(sched, t);
    if (!t || t >= end) break;
    out.push(t);
  }
  return out;
}

export async function runRoutine(id, manual = false) {
  const r = get('SELECT * FROM routines WHERE id = ?', id);
  if (!r) throw new Error('Routine not found');
  const threadId = createThread(r.agent_id, `Routine: ${r.name}`, 'routine');
  const prompt = `${r.instruction}\n\n(This is the scheduled routine "${r.name}".${r.silent_token ? ` If there is nothing worth reporting, reply with exactly ${SILENT}.` : ''})`;
  addMessage(threadId, 'user', prompt);
  const rr = uid();
  run('INSERT INTO routine_runs (id, routine_id, thread_id, status, note, at) VALUES (?, ?, ?, ?, ?, ?)', rr, id, threadId, 'running', '', now());
  patch('routines', id, { last_run: now(), ...(manual ? {} : { next_run: nextRun(r) }) });
  emit('routine_changed', { id });
  try {
    const res = await runAgent({ agentId: r.agent_id, threadId, prompt, source: 'routine' });
    const silent = res.text.trim() === SILENT;
    const note = silent ? 'Nothing to report.' : res.status === 'error' ? `Failed: ${res.error}` : res.text.replace(/[#*_`>]/g, '').replace(/\s+/g, ' ').trim().slice(0, 160);
    patch('routine_runs', rr, { status: silent ? 'silent' : res.status, note });
  } catch (e) {
    patch('routine_runs', rr, { status: 'error', note: e.message });
  }
  emit('routine_changed', { id });
}

let started = false;
export function startScheduler(runWorkflow) {
  if (started) return;
  started = true;
  // Fill in missing next_run values (new routines, or ones created while off).
  const tick = () => {
    const t = now();
    for (const r of all('SELECT * FROM routines WHERE active = 1')) {
      if (!r.next_run) { patch('routines', r.id, { next_run: nextRun(r) }); continue; }
      if (r.next_run <= t) {
        // If Crewbase was off for longer than an hour past the slot, skip it.
        if (t - r.next_run > 3600_000) { patch('routines', r.id, { next_run: nextRun(r) }); continue; }
        runRoutine(r.id).catch(() => {});
      }
    }
    for (const w of all('SELECT * FROM workflows')) {
      const trig = JSON.parse(w.graph).nodes?.find(n => n.type === 'trigger' && n.data?.kind === 'schedule');
      if (!trig) { if (w.next_run) patch('workflows', w.id, { next_run: null }); continue; }
      if (!w.next_run) { patch('workflows', w.id, { next_run: nextRun(trig.data) }); continue; }
      if (w.next_run <= t) {
        patch('workflows', w.id, { next_run: nextRun(trig.data) });
        if (t - w.next_run < 3600_000) runWorkflow(w.id, 'schedule', '').catch(() => {});
      }
    }
  };
  tick();
  setInterval(tick, 20_000);
}
