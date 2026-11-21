import React, { createContext, useCallback, useContext, useEffect, useState } from 'react';
import { api, onEvent } from './api.js';
import { Icon } from './ui.jsx';
import AgentsPage from './pages/Agents.jsx';
import TasksPage from './pages/Tasks.jsx';
import SchedulePage from './pages/Schedule.jsx';
import WorkflowsPage from './pages/Workflows.jsx';
import UsagePage from './pages/Usage.jsx';
import LibraryPage from './pages/Library.jsx';
import MarketplacePage from './pages/Marketplace.jsx';
import SettingsPage from './pages/Settings.jsx';

const Ctx = createContext(null);
export const useApp = () => useContext(Ctx);

const NAV = [
  { id: 'agents', icon: 'agents', label: 'Agents' },
  { id: 'workflows', icon: 'workflows', label: 'Workflows' },
  { id: 'tasks', icon: 'tasks', label: 'Tasks' },
  { id: 'schedule', icon: 'schedule', label: 'Schedule' },
  { id: 'usage', icon: 'usage', label: 'Usage' },
  { id: 'library', icon: 'library', label: 'Library' },
];
const NAV_BOTTOM = [
  { id: 'marketplace', icon: 'market', label: 'Marketplace' },
  { id: 'settings', icon: 'settings', label: 'Settings' },
];

// Hash routes: #/page/arg1/arg2
function readRoute() {
  const [page = 'agents', ...args] = location.hash.replace(/^#\/?/, '').split('/').filter(Boolean);
  return { page, args };
}

export default function App() {
  const [route, setRoute] = useState(readRoute);
  const [data, setData] = useState({ agents: [], providers: [], settings: {}, busy: [] });
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [taskBadge, setTaskBadge] = useState(0);

  const refresh = useCallback(async () => {
    try {
      setData(await api('/bootstrap'));
      setLoaded(true);
      setError('');
    } catch (e) { setError(e.message); }
  }, []);
  const refreshTasks = useCallback(() => api('/tasks').then(t => setTaskBadge(t.filter(x => x.status === 'needs_you').length)).catch(() => {}), []);

  useEffect(() => { refresh(); refreshTasks(); }, [refresh, refreshTasks]);
  useEffect(() => {
    const f = () => setRoute(readRoute());
    window.addEventListener('hashchange', f);
    return () => window.removeEventListener('hashchange', f);
  }, []);
  useEffect(() => onEvent(e => {
    if (e.type === 'agents_changed') refresh();
    if (e.type === 'task_changed') refreshTasks();
    if (e.type === 'thread_status') setData(d => {
      const busy = new Set(d.busy);
      if (e.status === 'running' || e.status === 'queued') busy.add(e.threadId); else busy.delete(e.threadId);
      return { ...d, busy: [...busy] };
    });
  }), [refresh, refreshTasks]);

  const go = useCallback((...parts) => { location.hash = `#/${parts.filter(Boolean).join('/')}`; }, []);
  const ctx = { ...data, refresh, go, route, agents: data.agents };

  const Page = {
    agents: AgentsPage, tasks: TasksPage, schedule: SchedulePage, workflows: WorkflowsPage,
    usage: UsagePage, library: LibraryPage, marketplace: MarketplacePage, settings: SettingsPage,
  }[route.page] || AgentsPage;

  return (
    <Ctx.Provider value={ctx}>
      <div className="app">
        <nav className="rail" aria-label="Main">
          <div className="rail-logo" title="Crewbase">
            <svg viewBox="0 0 32 32" width="26" height="26"><rect width="32" height="32" rx="9" fill="var(--accent)" /><circle cx="12" cy="15" r="3" fill="var(--accent-ink)" /><circle cx="20" cy="15" r="3" fill="var(--accent-ink)" /></svg>
          </div>
          {NAV.map(n => (
            <button key={n.id} className={`rail-btn ${route.page === n.id ? 'active' : ''}`} onClick={() => go(n.id)} title={n.label} aria-label={n.label}>
              <Icon name={n.icon} size={20} />
              {n.id === 'tasks' && taskBadge > 0 && <span className="badge">{taskBadge}</span>}
            </button>
          ))}
          <div className="rail-spacer" />
          {NAV_BOTTOM.map(n => (
            <button key={n.id} className={`rail-btn ${route.page === n.id ? 'active' : ''}`} onClick={() => go(n.id)} title={n.label} aria-label={n.label}>
              <Icon name={n.icon} size={20} />
            </button>
          ))}
        </nav>
        <main className="main">
          {error && <div className="banner error">Can’t reach the Crewbase server: {error}</div>}
          {loaded && <Page key={route.page} />}
        </main>
      </div>
    </Ctx.Provider>
  );
}
