// Stdio MCP server that each Claude agent run starts. Gives the agent:
//  - memory tools (save / list / forget) scoped to its own agent id
//  - tools for every connected app (Gmail, Slack, Notion, GitHub)
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { z } from 'zod';
import { all, run, uid, now, getSetting } from './db.js';
import { TOOLS, isConnected } from './apps.js';

const AGENT = process.env.CREWBASE_AGENT_ID;
const server = new McpServer({ name: 'crewbase', version: '0.1.0' });

const text = t => ({ content: [{ type: 'text', text: String(t) }] });
const safe = fn => async args => {
  try { return text(await fn(args)); } catch (e) { return { ...text(`Error: ${e.message}`), isError: true }; }
};

server.tool('save_memory', 'Save one lasting fact or preference about the user or their work, to remember in future chats. Keep it to one short sentence.',
  { text: z.string() }, safe(({ text: t }) => {
    const max = getSetting('memoriesPerAgent', 256);
    const count = all('SELECT id FROM memories WHERE agent_id = ?', AGENT).length;
    if (count >= max) return `Memory is full (${max}). Ask the user which memory to forget.`;
    run('INSERT INTO memories (id, agent_id, text, created_at) VALUES (?, ?, ?, ?)', uid(), AGENT, t, now());
    return 'Saved.';
  }));
server.tool('list_memories', 'List everything you have saved about the user.', {},
  safe(() => all('SELECT id, text FROM memories WHERE agent_id = ? ORDER BY created_at', AGENT).map(m => `${m.id}: ${m.text}`).join('\n') || 'No memories.'));
server.tool('forget_memory', 'Delete a saved memory by id.', { id: z.string() },
  safe(({ id }) => { run('DELETE FROM memories WHERE id = ? AND agent_id = ?', id, AGENT); return 'Forgotten.'; }));

const S = z.string();
const SCHEMAS = {
  github_list_repos: ['List your GitHub repositories, most recently updated first.', { limit: z.number().optional() }],
  github_list_issues: ['List issues and pull requests in a repo ("owner/name").', { repo: S, state: z.enum(['open', 'closed', 'all']).optional(), type: z.enum(['all', 'issue', 'pr']).optional() }],
  github_create_issue: ['Create an issue in a repo.', { repo: S, title: S, body: S.optional() }],
  github_comment: ['Comment on an issue or pull request.', { repo: S, number: z.number(), body: S }],
  slack_list_channels: ['List Slack channels.', {}],
  slack_read_channel: ['Read recent messages in a Slack channel (use the channel id).', { channel: S, limit: z.number().optional() }],
  slack_post_message: ['Post a message to a Slack channel. Only do this when the user asked you to.', { channel: S, text: S }],
  notion_search: ['Search Notion pages and databases shared with the integration.', { query: S }],
  notion_read_page: ['Read the text of a Notion page by id.', { page_id: S }],
  notion_create_page: ['Create a Notion page under a parent page.', { parent_page_id: S, title: S, content: S.optional() }],
  gmail_search: ['Search Gmail with Gmail query syntax (e.g. "is:unread newer_than:2d").', { query: S, limit: z.number().optional() }],
  gmail_read: ['Read one email by message id.', { id: S }],
  gmail_create_draft: ['Save an email draft (never sends).', { to: S, subject: S, body: S }],
};

for (const [name, [desc, shape]] of Object.entries(SCHEMAS)) {
  const app = name.split('_')[0];
  if (!isConnected(app)) continue;
  server.tool(name, desc, shape, safe(args => TOOLS[name](args)));
}

await server.connect(new StdioServerTransport());
