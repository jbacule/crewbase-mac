// Fetch helpers and the live event stream.
export async function api(path, opts = {}) {
  const res = await fetch(`/api${path}`, {
    method: opts.method || (opts.body ? 'POST' : 'GET'),
    headers: opts.body instanceof FormData ? undefined : { 'Content-Type': 'application/json' },
    body: opts.body instanceof FormData ? opts.body : opts.body ? JSON.stringify(opts.body) : undefined,
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `Request failed (${res.status})`);
  return data;
}

const listeners = new Set();
let es;
export function onEvent(fn) {
  if (!es) {
    es = new EventSource('/api/events');
    es.onmessage = e => { const d = JSON.parse(e.data); listeners.forEach(l => l(d)); };
  }
  listeners.add(fn);
  return () => listeners.delete(fn);
}
