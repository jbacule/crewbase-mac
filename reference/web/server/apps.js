// Connected apps: Gmail, Slack, Notion and GitHub. Tokens live only in the local database.
import { get, run, now } from './db.js';

export const APP_CATALOG = [
  {
    id: 'gmail', name: 'Gmail', category: 'Productivity', auth: 'oauth',
    blurb: 'Search, read and draft email',
    help: 'Create an OAuth client (type: Web application) in Google Cloud Console, enable the Gmail API, and add the redirect URL shown below. Paste the client ID and secret, then sign in with Google.',
    fields: [
      { key: 'clientId', label: 'Client ID' },
      { key: 'clientSecret', label: 'Client Secret', secret: true },
    ],
    tools: ['gmail_search', 'gmail_read', 'gmail_create_draft'],
  },
  {
    id: 'slack', name: 'Slack', category: 'Productivity', auth: 'token',
    blurb: 'Read channels and post messages',
    help: 'Create a Slack app at api.slack.com/apps, add bot scopes channels:read, channels:history, chat:write, install it to your workspace, and paste the Bot User OAuth Token (starts with xoxb-). Invite the bot to channels it should read.',
    fields: [{ key: 'token', label: 'Bot Token', secret: true, placeholder: 'xoxb-…' }],
    tools: ['slack_list_channels', 'slack_read_channel', 'slack_post_message'],
  },
  {
    id: 'notion', name: 'Notion', category: 'Documents', auth: 'token',
    blurb: 'Search, read and create pages',
    help: 'Create an internal integration at notion.so/my-integrations, copy its secret, then share the pages you want agents to see with that integration (••• → Connections).',
    fields: [{ key: 'token', label: 'Integration Secret', secret: true, placeholder: 'ntn_…' }],
    tools: ['notion_search', 'notion_read_page', 'notion_create_page'],
  },
  {
    id: 'github', name: 'GitHub', category: 'Coding', auth: 'token',
    blurb: 'Repositories, issues and pull requests',
    help: 'Create a fine-grained personal access token at github.com/settings/tokens with read access to repositories and read/write access to issues, then paste it here.',
    fields: [{ key: 'token', label: 'Personal Access Token', secret: true, placeholder: 'github_pat_…' }],
    tools: ['github_list_repos', 'github_list_issues', 'github_create_issue', 'github_comment'],
  },
];

export function appConfig(id) {
  const r = get('SELECT * FROM apps WHERE id = ?', id);
  if (!r) return null;
  return { ...r, config: JSON.parse(r.config || '{}') };
}
export function saveApp(id, config, account) {
  run(`INSERT INTO apps (id, config, account, connected_at) VALUES (?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET config = excluded.config, account = excluded.account, connected_at = excluded.connected_at`,
    id, JSON.stringify(config), account || null, now());
}
export function removeApp(id) { run('DELETE FROM apps WHERE id = ?', id); }
export function isConnected(id) {
  const a = appConfig(id);
  if (!a) return false;
  return id === 'gmail' ? !!a.config.refreshToken : !!a.config.token;
}

async function jfetch(url, opts = {}) {
  const res = await fetch(url, opts);
  const text = await res.text();
  let body; try { body = JSON.parse(text); } catch { body = text; }
  if (!res.ok) throw new Error(`${res.status} ${typeof body === 'string' ? body.slice(0, 300) : JSON.stringify(body).slice(0, 300)}`);
  return body;
}

// ---------- Verification (used when connecting) ----------
export async function verifyApp(id, config) {
  if (id === 'github') {
    const me = await jfetch('https://api.github.com/user', { headers: gh(config.token) });
    return me.login;
  }
  if (id === 'slack') {
    const r = await jfetch('https://slack.com/api/auth.test', { headers: { Authorization: `Bearer ${config.token}` } });
    if (!r.ok) throw new Error(r.error);
    return `${r.team} (${r.user})`;
  }
  if (id === 'notion') {
    const r = await jfetch('https://api.notion.com/v1/users/me', { headers: notion(config.token) });
    return r.name || r.bot?.workspace_name || 'Notion integration';
  }
  throw new Error('Unknown app');
}

// ---------- GitHub ----------
const gh = t => ({ Authorization: `Bearer ${t}`, Accept: 'application/vnd.github+json', 'User-Agent': 'crewbase-local' });

// ---------- Notion ----------
const notion = t => ({ Authorization: `Bearer ${t}`, 'Notion-Version': '2022-06-28', 'Content-Type': 'application/json' });
const richText = arr => (arr || []).map(t => t.plain_text).join('');

// ---------- Gmail OAuth ----------
export function gmailAuthUrl(clientId, redirectUri, state) {
  const p = new URLSearchParams({
    client_id: clientId, redirect_uri: redirectUri, response_type: 'code', access_type: 'offline', prompt: 'consent', state,
    scope: 'https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/gmail.compose https://www.googleapis.com/auth/userinfo.email',
  });
  return `https://accounts.google.com/o/oauth2/v2/auth?${p}`;
}
export async function gmailExchange(code, cfg, redirectUri) {
  const tok = await jfetch('https://oauth2.googleapis.com/token', {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ code, client_id: cfg.clientId, client_secret: cfg.clientSecret, redirect_uri: redirectUri, grant_type: 'authorization_code' }),
  });
  const info = await jfetch('https://www.googleapis.com/oauth2/v2/userinfo', { headers: { Authorization: `Bearer ${tok.access_token}` } });
  return { ...cfg, refreshToken: tok.refresh_token, accessToken: tok.access_token, expiresAt: Date.now() + tok.expires_in * 1000, email: info.email };
}
async function gmailToken() {
  const a = appConfig('gmail');
  if (!a?.config.refreshToken) throw new Error('Gmail is not connected');
  const c = a.config;
  if (c.accessToken && c.expiresAt > Date.now() + 60_000) return c.accessToken;
  const tok = await jfetch('https://oauth2.googleapis.com/token', {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ client_id: c.clientId, client_secret: c.clientSecret, refresh_token: c.refreshToken, grant_type: 'refresh_token' }),
  });
  saveApp('gmail', { ...c, accessToken: tok.access_token, expiresAt: Date.now() + tok.expires_in * 1000 }, a.account);
  return tok.access_token;
}
const b64url = s => Buffer.from(s).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function decodePart(p) {
  if (!p) return '';
  if (p.mimeType === 'text/plain' && p.body?.data) return Buffer.from(p.body.data, 'base64').toString('utf8');
  for (const part of p.parts || []) { const t = decodePart(part); if (t) return t; }
  if (p.body?.data) return Buffer.from(p.body.data, 'base64').toString('utf8').replace(/<[^>]+>/g, ' ');
  return '';
}

// ---------- Tool implementations (called by the MCP server) ----------
export const TOOLS = {
  async github_list_repos({ limit = 30 }) {
    const t = appConfig('github').config.token;
    const r = await jfetch(`https://api.github.com/user/repos?sort=updated&per_page=${Math.min(limit, 100)}`, { headers: gh(t) });
    return r.map(x => `${x.full_name}${x.private ? ' (private)' : ''} — ${x.description || ''}`).join('\n');
  },
  async github_list_issues({ repo, state = 'open', type = 'all' }) {
    const t = appConfig('github').config.token;
    const r = await jfetch(`https://api.github.com/repos/${repo}/issues?state=${state}&per_page=50`, { headers: gh(t) });
    return r.filter(i => type === 'all' || (type === 'pr' ? i.pull_request : !i.pull_request))
      .map(i => `#${i.number} [${i.pull_request ? 'PR' : 'issue'}] ${i.title} (by ${i.user.login}) ${i.html_url}`).join('\n') || 'None.';
  },
  async github_create_issue({ repo, title, body = '' }) {
    const t = appConfig('github').config.token;
    const r = await jfetch(`https://api.github.com/repos/${repo}/issues`, { method: 'POST', headers: gh(t), body: JSON.stringify({ title, body }) });
    return `Created #${r.number}: ${r.html_url}`;
  },
  async github_comment({ repo, number, body }) {
    const t = appConfig('github').config.token;
    const r = await jfetch(`https://api.github.com/repos/${repo}/issues/${number}/comments`, { method: 'POST', headers: gh(t), body: JSON.stringify({ body }) });
    return `Commented: ${r.html_url}`;
  },

  async slack_list_channels() {
    const t = appConfig('slack').config.token;
    const r = await jfetch('https://slack.com/api/conversations.list?limit=200&exclude_archived=true', { headers: { Authorization: `Bearer ${t}` } });
    if (!r.ok) throw new Error(r.error);
    return r.channels.map(c => `#${c.name} (${c.id})${c.is_member ? '' : ' — bot not a member'}`).join('\n');
  },
  async slack_read_channel({ channel, limit = 20 }) {
    const t = appConfig('slack').config.token;
    const r = await jfetch(`https://slack.com/api/conversations.history?channel=${encodeURIComponent(channel)}&limit=${limit}`, { headers: { Authorization: `Bearer ${t}` } });
    if (!r.ok) throw new Error(r.error);
    return r.messages.reverse().map(m => `[${new Date(Number(m.ts) * 1000).toISOString()}] ${m.user || m.bot_id}: ${m.text}`).join('\n');
  },
  async slack_post_message({ channel, text }) {
    const t = appConfig('slack').config.token;
    const r = await jfetch('https://slack.com/api/chat.postMessage', {
      method: 'POST', headers: { Authorization: `Bearer ${t}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ channel, text }),
    });
    if (!r.ok) throw new Error(r.error);
    return `Posted to ${channel} (ts ${r.ts})`;
  },

  async notion_search({ query }) {
    const t = appConfig('notion').config.token;
    const r = await jfetch('https://api.notion.com/v1/search', { method: 'POST', headers: notion(t), body: JSON.stringify({ query, page_size: 20 }) });
    return r.results.map(p => {
      const title = p.object === 'page'
        ? richText(Object.values(p.properties || {}).find(v => v.type === 'title')?.title)
        : richText(p.title);
      return `${p.object} ${p.id} — ${title || '(untitled)'} ${p.url}`;
    }).join('\n') || 'No results. Pages must be shared with the integration.';
  },
  async notion_read_page({ page_id }) {
    const t = appConfig('notion').config.token;
    const r = await jfetch(`https://api.notion.com/v1/blocks/${page_id}/children?page_size=100`, { headers: notion(t) });
    return r.results.map(b => {
      const v = b[b.type];
      const txt = richText(v?.rich_text);
      if (b.type.startsWith('heading')) return `# ${txt}`;
      if (b.type.includes('list_item')) return `- ${txt}`;
      if (b.type === 'to_do') return `[${v.checked ? 'x' : ' '}] ${txt}`;
      return txt;
    }).filter(Boolean).join('\n');
  },
  async notion_create_page({ parent_page_id, title, content = '' }) {
    const t = appConfig('notion').config.token;
    const children = content.split('\n').filter(Boolean).slice(0, 100).map(line => ({
      object: 'block', type: 'paragraph', paragraph: { rich_text: [{ type: 'text', text: { content: line.slice(0, 2000) } }] },
    }));
    const r = await jfetch('https://api.notion.com/v1/pages', {
      method: 'POST', headers: notion(t),
      body: JSON.stringify({ parent: { page_id: parent_page_id }, properties: { title: { title: [{ text: { content: title } }] } }, children }),
    });
    return `Created page: ${r.url}`;
  },

  async gmail_search({ query, limit = 10 }) {
    const tok = await gmailToken();
    const h = { Authorization: `Bearer ${tok}` };
    const list = await jfetch(`https://gmail.googleapis.com/gmail/v1/users/me/messages?q=${encodeURIComponent(query)}&maxResults=${limit}`, { headers: h });
    const out = [];
    for (const m of list.messages || []) {
      const msg = await jfetch(`https://gmail.googleapis.com/gmail/v1/users/me/messages/${m.id}?format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=Date`, { headers: h });
      const hd = Object.fromEntries(msg.payload.headers.map(x => [x.name, x.value]));
      out.push(`${m.id} | ${hd.Date} | ${hd.From} | ${hd.Subject} | ${msg.snippet}`);
    }
    return out.join('\n') || 'No messages.';
  },
  async gmail_read({ id }) {
    const tok = await gmailToken();
    const msg = await jfetch(`https://gmail.googleapis.com/gmail/v1/users/me/messages/${id}?format=full`, { headers: { Authorization: `Bearer ${tok}` } });
    const hd = Object.fromEntries(msg.payload.headers.map(x => [x.name, x.value]));
    return `From: ${hd.From}\nTo: ${hd.To}\nDate: ${hd.Date}\nSubject: ${hd.Subject}\n\n${decodePart(msg.payload).slice(0, 20000)}`;
  },
  async gmail_create_draft({ to, subject, body }) {
    const tok = await gmailToken();
    const raw = b64url(`To: ${to}\r\nSubject: ${subject}\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n${body}`);
    const r = await jfetch('https://gmail.googleapis.com/gmail/v1/users/me/drafts', {
      method: 'POST', headers: { Authorization: `Bearer ${tok}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ message: { raw } }),
    });
    return `Draft saved (id ${r.id}). It was not sent; open Gmail to review and send it.`;
  },
};
