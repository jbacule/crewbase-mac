# Crewbase

A lite, local multi-agent workspace. It drives the agent CLIs already installed on your Mac (Claude Code, Codex, Gemini, OpenCode), so your existing sign-ins are reused and no API key is required.

## Run It

```bash
npm install
npm start
```

Then open http://localhost:4317. Everything is stored in `data/` (SQLite database plus one workspace folder per agent).

For UI development with hot reload: `npm run dev` (UI on port 5317, API on 4317).

## Features

| Area | What It Does |
|---|---|
| Agents | Chat with agents. Claude streams live; tool steps show under each reply. Attach files. Each agent has its own provider, model, effort, instructions, memories, skills and permissions. |
| Tasks | Hand a job to an agent and keep working. Tasks are grouped as Needs You, Working, Waiting, Failed and Done. |
| Schedule | Routines run an agent on a timer (hourly, daily, weekdays, weekly, monthly). Each run leaves a note on a month calendar. |
| Workflows | A node canvas: Trigger (manual, schedule, webhook), Prompt, LLM, Agent, Condition, Approval, Output. Steps pass text along edges. |
| Usage | Cost (from Claude Code) and tokens, a daily chart, and breakdowns by model, agent, day, skill and source. |
| Library | Every file agents create or you upload, per agent, with preview and download. |
| Marketplace | Apps (Gmail, Slack, Notion, GitHub), ready-made agents, and skills. Import a skill from a GitHub `SKILL.md` link or write your own. |
| Settings | Providers (detected CLIs, test connection, optional API key, model list, use-my-Claude-Code-setup), agent defaults, memory, vault. |

## How Providers Work

| Provider | Runs | Notes |
|---|---|---|
| Claude | `claude -p --output-format stream-json` | Live streaming, session resume, apps, memory tool, native skills, exact cost. |
| ChatGPT | `codex exec --json` | Session resume; tokens only (no price). |
| Gemini, OpenCode | Plain-text mode | No resume; recent history is sent each turn. |

Permissions: **Standard** lets an agent read, search the web, write files in its own workspace and use connected apps. **Full access** skips all permission checks, including shell commands.

## Connecting Apps

- **GitHub**: a fine-grained personal access token.
- **Slack**: a bot token (`xoxb-…`) with `channels:read`, `channels:history`, `chat:write`.
- **Notion**: an internal integration secret; share pages with the integration.
- **Gmail**: a Google OAuth client (Web application) with the Gmail API enabled and the redirect URL shown in the dialog. Agents can search, read and save drafts; they cannot send.

Tokens and vault secrets are kept in `data/crewbase.db` (owner-only permissions) and never leave this Mac except to the service they belong to.
