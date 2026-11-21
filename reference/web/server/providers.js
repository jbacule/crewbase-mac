// Providers are the agent CLIs installed on this Mac. Crewbase drives them headless,
// so your existing sign-ins (Claude subscription, ChatGPT account) are reused as-is.
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { getSetting, setSetting } from './db.js';

const pexec = promisify(execFile);

export const PROVIDERS = {
  claude: {
    id: 'claude', name: 'Claude', bin: 'claude', runtime: 'Claude Code CLI',
    streaming: true, resumable: true, apps: true, skills: true,
    apiKeyEnv: 'ANTHROPIC_API_KEY',
    signIn: 'Run `claude` in a terminal and sign in, or add an Anthropic API key.',
    models: [
      { id: 'claude-opus-5-5', name: 'Claude Opus 5.5' },
      { id: 'claude-sonnet-5-5', name: 'Claude Sonnet 5.5' },
      { id: 'claude-haiku-5-5', name: 'Claude Haiku 5.5' },
      { id: 'claude-fable-5-2', name: 'Claude Fable 5.2' },
    ],
    defaultModel: 'claude-sonnet-5-5',
    efforts: ['low', 'medium', 'high', 'xhigh', 'max'],
  },
  codex: {
    id: 'codex', name: 'ChatGPT', bin: 'codex', runtime: 'Codex CLI',
    streaming: false, resumable: true, apps: false, skills: false,
    apiKeyEnv: 'OPENAI_API_KEY',
    signIn: 'Run `codex login` in a terminal, or add an OpenAI API key.',
    models: [
      { id: 'gpt-6.2-sol', name: 'GPT-6.2-Sol' },
      { id: 'gpt-6.2-astra', name: 'GPT-6.2-Astra' },
      { id: 'gpt-6.1-terra', name: 'GPT-6.1 Terra' },
      { id: 'gpt-6-luna', name: 'GPT-6-Luna' },
    ],
    defaultModel: 'gpt-6.2-sol',
    efforts: ['low', 'medium', 'high'],
  },
  gemini: {
    id: 'gemini', name: 'Gemini', bin: 'gemini', runtime: 'Gemini CLI',
    streaming: false, resumable: false, apps: false, skills: false,
    apiKeyEnv: 'GEMINI_API_KEY',
    signIn: 'Run `gemini` in a terminal and sign in, or add a Gemini API key.',
    models: [{ id: 'default', name: 'CLI default' }],
    defaultModel: 'default', efforts: [],
  },
  opencode: {
    id: 'opencode', name: 'OpenCode', bin: 'opencode', runtime: 'OpenCode CLI',
    streaming: false, resumable: false, apps: false, skills: false,
    apiKeyEnv: null,
    signIn: 'Run `opencode auth login` in a terminal.',
    models: [{ id: 'default', name: 'CLI default' }],
    defaultModel: 'default', efforts: [],
  },
};

let cache = null;
let cacheAt = 0;

async function detectOne(p) {
  try {
    const { stdout: where } = await pexec('/bin/zsh', ['-lc', `command -v ${p.bin}`], { timeout: 8000 });
    const binPath = where.trim();
    if (!binPath) return { installed: false };
    let version = '';
    try {
      const { stdout } = await pexec(binPath, ['--version'], { timeout: 8000 });
      version = stdout.trim().split('\n')[0];
    } catch {}
    return { installed: true, path: binPath, version };
  } catch {
    return { installed: false };
  }
}

export async function detectProviders(force = false) {
  if (cache && !force && Date.now() - cacheAt < 60_000) return cache;
  const entries = await Promise.all(Object.values(PROVIDERS).map(async p => [p.id, await detectOne(p)]));
  cache = Object.fromEntries(entries);
  cacheAt = Date.now();
  return cache;
}

export function binPath(id) {
  return cache?.[id]?.path || PROVIDERS[id].bin;
}

// Per-provider user config stored in settings: enabled models, API key, use-my-setup flag.
export function providerConfig(id) {
  const all = getSetting('providers', {});
  const p = PROVIDERS[id];
  return {
    hiddenModels: [],
    apiKey: '',
    useMySetup: false,
    ...all[id],
    defaultModel: all[id]?.defaultModel || p.defaultModel,
  };
}
export function saveProviderConfig(id, fields) {
  const all = getSetting('providers', {});
  all[id] = { ...all[id], ...fields };
  setSetting('providers', all);
}

export async function listProviders() {
  const det = await detectProviders();
  return Object.values(PROVIDERS).map(p => {
    const cfg = providerConfig(p.id);
    return {
      ...p,
      ...det[p.id],
      hasApiKey: !!cfg.apiKey,
      useMySetup: !!cfg.useMySetup,
      hiddenModels: cfg.hiddenModels,
      defaultModel: cfg.defaultModel,
    };
  });
}
