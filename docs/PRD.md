# Crewbase for Mac: Product Requirements

| | |
|---|---|
| Status | Approved for build |
| Date | 2026-11-21 |
| Platform | macOS 14 Sonoma and later, Apple silicon and Intel |
| Language | Swift 6, SwiftUI |
| Distribution | Developer ID signed and notarized DMG (not sandboxed, not Mac App Store) |
| Reference | `reference/web/` holds a working Node/React prototype of the same product. Its server code is the source of truth for CLI flags and output parsing. |

## 1. Summary

Crewbase is a native Mac app for running a small crew of AI agents. It does not call model APIs itself. It drives the agent CLIs already installed on the Mac (Claude Code, Codex, Gemini CLI, OpenCode), so people reuse their existing subscriptions and sign-ins. On top of plain chat it adds background tasks, scheduled routines, a workflow canvas, usage tracking, a file library, app connections (Gmail, Slack, Jira, Notion, GitHub), skills and a screen-edge dock for quick access.

The feature set is modeled on an existing commercial app the user likes. Crewbase must have its own name, icon, colors and copy. Do not copy that app's name, branding, artwork or text.

## 2. Goals and Non-Goals

**Goals**
- Chat with several agents, each with its own provider, model, account, instructions, memories and skills.
- Keep work for different clients apart: client spaces group agents and carry each client's brief, memories, account, app connections, folder and usage.
- Reuse CLI sign-ins, including several accounts per provider, added through the browser.
- Let agents work in the background (tasks, routines, workflows) and notify the user when something needs them.
- Feel like a Mac app: fast, keyboard-friendly, native controls, menu bar presence, Keychain for secrets.
- Keep every byte of user data on the Mac.

**Non-goals for v1**
- Multi-user features (members, permissions, audit log), remote desktop, team sync.
- Image and video generation steps in workflows.
- Windows or Linux.
- Mac App Store distribution.
- Downloading or bundling CLIs (planned for later; v1 uses what is installed).

## 3. Users

One technical person on their own Mac who already uses Claude Code and/or Codex, wants several specialized agents, and wants routine work done on a schedule without keeping a terminal open.

## 4. Design Principles

1. **Native feel, custom look.** Native behavior (keyboard, menus, windows, shortcuts, accessibility, SF Symbols, system font, light and dark mode), but every visible control uses the custom component styles in `docs/DESIGN.md` › Components. No default SwiftUI or AppKit control chrome (bezeled buttons, system pickers, toggles, segmented controls, focus rings).
2. **Calm by default.** Dark-leaning neutral surfaces, one accent color (teal `#2DD4BF`), no decoration that does not carry meaning.
3. **Show work, hide noise.** Replies stream live; tool steps collapse under a "N steps" disclosure.
4. **Never surprise.** Destructive actions confirm. Agents never send email; they save drafts.
5. **Title Case** for titles, headings and UI labels; sentence case for body text, helper text and errors.

The design artifact (see section 13) is the visual reference for every screen.

## 5. Architecture

```
crewbase-mac/
  project.yml                  XcodeGen spec (app target + test target)
  App/                         SwiftUI app target "Crewbase"
    CrewbaseApp.swift          @main, scenes: main window, MenuBarExtra, Settings
    Views/                     One folder per area (Agents, Tasks, Schedule, Workflows, Usage, Library, Marketplace, Settings, Dock)
    Resources/                 Assets.xcassets (AppIcon, AccentColor), Info.plist, entitlements
  Packages/CrewbaseCore/       Local Swift package, no UI imports
    Sources/CrewbaseCore/
      Database/                GRDB setup, migrations, records
      Providers/               Detection, accounts, runners, output parsers
      Runs/                    RunQueue actor, run events
      Memory/ Skills/ Apps/ Vault/ Scheduler/ Workflows/ Usage/ Library/
      ToolServer/              MCP stdio server (memory + app tools)
    Tests/CrewbaseCoreTests/   Unit tests with fixtures
  reference/web/               Prototype (read-only reference)
  docs/                        PRD.md, design links
```

**Dependencies (Swift Package Manager):** GRDB.swift (SQLite), modelcontextprotocol/swift-sdk (MCP tool server), gonzalezreal/swift-markdown-ui (chat Markdown), mgriebling/SwiftMath (LaTeX, MIT, Phase 12), KeychainAccess or a small in-house Keychain wrapper. Prefer few dependencies; pin exact minor versions. Bundled resource: `mermaid.min.js` 11.4.1 (MIT, license file alongside it in `App/Resources/Mermaid/`).

**Process model**
- The app is one binary. Launched with `--mcp-server`, it skips the UI and runs the MCP stdio tool server (section 7.4). Agent runs point Claude Code at this binary through `--mcp-config`.
- All CLI runs go through a single `RunQueue` actor with a configurable concurrency limit (default: no limit). Each run is a `Process` with stdout/stderr pipes, read line by line into an `AsyncStream<RunEvent>`.
- UI state uses the Observation framework (`@Observable`). Database changes are observed with GRDB `ValueObservation`.

**App Sandbox:** off. The app must run executables in the user's home and Homebrew folders and read CLI config folders. Hardened Runtime on, for notarization.

**Data locations**
- `~/Library/Application Support/Crewbase/crewbase.sqlite` (file mode 0600)
- `~/Library/Application Support/Crewbase/accounts/<account-id>/` (one CLI config folder per account)
- `~/Crewbase/<space-slug>/<agent-slug>/` (each agent's workspace, visible in Finder; `uploads/` inside holds attachments). Agents in no space use `~/Crewbase/Personal/<agent-slug>/`. Moving an agent to another space moves its folder.
- Keychain service `app.crewbase.mac` for app tokens, provider API keys and vault items.

## 6. Data Model

All ids are UUID strings; times are Unix milliseconds.

| Table | Columns |
|---|---|
| `setting` | key, value (JSON) |
| `account` | id, provider, label, email, configDir, isDefault, createdAt |
| `space` | id, name, slug, color (hex), icon (SF Symbol name), brief (Markdown), defaultAccountByProvider (JSON: provider → accountId), globalFallbackOff (JSON array of app ids), sortOrder, archived, createdAt, updatedAt |
| `agent` | id, spaceId (nullable = Personal), name, title, summary, avatar (emoji), color (hex), provider, model, effort, accountId (nullable = default account), instructions, permission (`standard` \| `full`), pinnedToDock, workspaceDir, createdAt, updatedAt, pinned, muted, hidden, markedUnread, listOrder (nullable; Manual sort position in its space section) |
| `thread` | id, agentId, title, provider, sessionId (CLI session for resume), source (`chat` \| `task` \| `routine` \| `workflow` \| `test` \| `channel`), channelId (nullable: set on an agent's thread inside a channel; deleting the channel deletes it), createdAt, updatedAt. An agent's main chat is its first `chat` thread; every other thread is a side thread. A new thread is titled after its first message (first 40 characters). |
| `message` | id, threadId, role (`user` \| `assistant`), content, meta (JSON: steps, attachments, runId, model, status, error, durationMs), createdAt |
| `run` | id, agentId, spaceId, threadId, accountId, source, provider, model, status, error, costUsd, inputTokens, outputTokens, cacheRead, cacheWrite, skills (JSON array of names), agentName and spaceName (as they were at run time), startedAt, finishedAt. agentId, threadId, spaceId and accountId are plain values without foreign keys, so runs outlive what they point at. |
| `channel` | id, spaceId (nullable = Personal), name, title, instructions, leadAgentId (nullable; a lead who leaves passes the lead to the next member), keepMemories, createdAt, updatedAt, lastReadAt, pinned, muted, hidden, markedUnread, listOrder |
| `channelMember` | channelId, agentId, addedAt (member order; the first member picked is the default lead). 2 to 8 members. |
| `channelMessage` | id, channelId, role (`user` \| `agent` \| `system`), agentId (agent replies; a plain value, so replies outlive the agent), content, meta (JSON: runId, model, provider, status, error, durationMs, steps, the agent's name/avatar/color at reply time; `user` rows: reason (`mention` \| `everyone` \| `reply` \| `lead` \| `assigned`), delivered agent ids, replyTo {messageId, agentId, agentName, excerpt}; `system` rows: kind (`assigned` \| `newConversation`) and assigned agent ids), createdAt |
| `agent` (Phase 11 additions) | chatColor (hex, nullable), backupModels (JSON: [{provider, model, accountId}]), askBeforeSwitching, whileWorking (`default` \| `queue` \| `steer`), extraFolders and excludedFolders (JSON arrays of paths), autoNewChat, showPlanFirst, notifyLevel (`all` \| `needs_me` \| `nothing`) |
| `openTab` | agentId, threadId, position. The side-thread tabs open in an agent's chat header. |
| Phase 12 additions | `messageReaction` (messageId, emoji, actor `user` \| `agent`, createdAt; key on all three but createdAt), `messagePin` (messageId, threadId, pinnedAt), `messageAttachment` (id, messageId, path, name, size, kind `image` \| `file`, addedBy, createdAt: files an agent attached), `thread.seedTranscript` (Branch from Here), thread source `side` (Side Question), `message.meta` kind (`reaction`) and replyTo {messageId, author, excerpt}. All cascade with their message. |
| `task` | id, agentId, threadId, prompt, status (`waiting` \| `working` \| `needs_you` \| `done` \| `failed` \| `stopped`), summary, createdAt, updatedAt |
| `routine` | id, agentId, name, instruction, freq (`hourly` \| `daily` \| `weekdays` \| `weekly` \| `monthly`), weekday, monthday, time ("HH:mm"), active, silentToken, nextRun, lastRun, createdAt |
| `routineRun` | id, routineId, threadId, status (`running` \| `done` \| `silent` \| `error`), note, at |
| `memory` | id, agentId (nullable), spaceId (nullable), channelId (nullable), text, savedBy, createdAt. Exactly one of agentId, spaceId or channelId is set: agent memories are private to the agent; space memories are shared by every agent in that space; channel memories load only into that channel's runs. |
| `skill` | id, slug (unique), name, summary, body (Markdown), category, source (`marketplace` \| `custom` \| `github`), createdAt |
| `agentSkill` | agentId, skillId |
| `appConnection` | id, app (`gmail` \| `slack` \| `jira` \| `notion` \| `github`), spaceId (nullable = Global), account (display), connectedAt. Unique on (app, spaceId). Secrets live in Keychain under a key that includes the space. |
| `vaultItem` | id, name (unique), kind (`api_key` \| `token` \| `note`), createdAt. Value lives in Keychain. |
| `workflow` | id, name, graph (JSON: nodes, edges), nextRun, createdAt, updatedAt |
| `workflowRun` | id, workflowId, status (`running` \| `waiting_approval` \| `done` \| `error` \| `rejected`), trigger, log (JSON), waitingNode, state (JSON), startedAt, finishedAt |

Deleting an agent removes it from its channels (a channel left with one member keeps its history and shows "Add a member to keep going"). Foreign keys cascade on delete, except for `run`: runs are kept when their agent, thread, space or account is deleted, so usage history (per client too) survives, and Usage labels them by the stored names, e.g. "Writer (Deleted)". Seed one agent ("Assistant", Claude, `claude-sonnet-5-5`, effort `medium`) on first launch.

## 7. Functional Requirements

### 7.1 Providers

| Provider | Binary | Mode | Capabilities |
|---|---|---|---|
| Claude | `claude` | Streaming JSON | Live text, tool steps, resume, MCP tools (memory + apps), native skills, exact cost, rate-limit utilization |
| ChatGPT | `codex` | JSON events | Final text per message, tool steps, resume, tokens (no cost) |
| Gemini | `gemini` | Plain text | No resume: send recent history each turn |
| OpenCode | `opencode` | Plain text | No resume: send recent history each turn |

**Detection**
- GUI apps get a minimal PATH, so resolve each binary with the login shell: `/bin/zsh -lc 'command -v <bin>'`. Fall back to `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.bun/bin`, and `~/.nvm/versions/node/*/bin`.
- Version: `<bin> --version` (first line).
- Sign-in state: `claude auth status` (JSON with `loggedIn`, `authMethod`, email if present) and `codex login status` (text, e.g. "Logged in using ChatGPT"). Run with the account's config folder (below).
- Cache results for 60 seconds; "Check Again" forces a refresh.

**Models (editable list per provider; user can hide models from the picker)**
- Claude: `claude-opus-5-5`, `claude-sonnet-5-5` (default), `claude-haiku-5-5`, `claude-fable-5-2`. Efforts: low, medium, high, xhigh, max.
- ChatGPT: `gpt-6.2-sol` (default), `gpt-6.2-astra`, `gpt-6.1-terra`, `gpt-6-luna`. Efforts: low, medium, high.
- Gemini, OpenCode: "CLI default".

**Accounts (multi-account sign-in)**
- "Add Account" creates `accounts/<id>/` and runs the CLI's sign-in with its config pointed there:
  - Claude: `CLAUDE_CONFIG_DIR=<dir> claude auth login`
  - Codex: `CODEX_HOME=<dir> codex login`
- The CLI opens the browser. If it instead prints a URL and asks for a code, open the URL with `NSWorkspace` and show a field that writes the pasted code to the process's stdin. Verify the exact behavior on the installed CLI versions before building the UI, and support both.
- When the process exits, run the status command with the same folder; store the email as the account label.
- The person's existing CLI login (no config folder override) appears as the account "This Mac's Sign-In" and is the default.
- Each agent may pick an account. Every run sets `CLAUDE_CONFIG_DIR` / `CODEX_HOME` to that account's folder.
- **Pool accounts (Claude only):** optional toggle. Claude's stream emits `rate_limit_event` with `rate_limit_info.unifiedWindows.<window>.utilization` (0 to 1) and `resetsAt`. Record the latest per account. When the chosen account is at or above 0.9, use the pooled account whose limit resets soonest and is below 0.9.
- Optional API key per provider (stored in Keychain), passed as `ANTHROPIC_API_KEY` / `OPENAI_API_KEY` / `GEMINI_API_KEY`.

**"Use My Claude Code Setup"** toggle (default off). Off: pass `--setting-sources project,local --strict-mcp-config`. On: omit both so the person's `~/.claude` settings, skills, plugins, hooks and MCP servers load.

**Test Connection:** run a throwaway agent with the prompt "Reply with exactly: OK" and show the reply or the error.

### 7.2 Runs

Port the logic of `reference/web/server/runner.js`. Key details:

**Claude**
```
claude -p <prompt> --output-format stream-json --verbose --include-partial-messages
  --model <model> --effort <effort> --append-system-prompt <system prompt>
  --mcp-config <json pointing at this app binary with --mcp-server and env CREWBASE_AGENT_ID>
  [--setting-sources project,local --strict-mcp-config]
  [--resume <sessionId>]
  standard: --permission-mode acceptEdits --allowedTools mcp__crewbase Read Glob Grep WebSearch WebFetch Skill Write Edit
  full:     --permission-mode bypassPermissions
cwd = agent workspace
```
Parse each stdout line as JSON:
- `system/init` → sessionId.
- `stream_event` with `content_block_delta.text_delta` → append text (ignore events with `parent_tool_use_id`). On `message_start` after existing text, insert a blank line.
- `assistant` messages → each `tool_use` block becomes a step `{name, detail}`; strip the `mcp__crewbase__` prefix; de-duplicate by `tool_use.id` (messages can repeat).
- `rate_limit_event` → update account utilization.
- `result` → `total_cost_usd`, `usage` (input = input_tokens + cache_creation_input_tokens; cacheRead = cache_read_input_tokens; cacheWrite = cache_creation_input_tokens; output), `is_error`. If no text arrived, use `result`.

**Codex**
```
new:    codex exec --json --skip-git-repo-check -m <model> -c model_reasoning_effort="<effort>" -s workspace-write -C <workspace> <prompt>
resume: codex exec resume --json --skip-git-repo-check -m <model> <sessionId> <prompt>
full access: --dangerously-bypass-approvals-and-sandbox instead of -s
```
On the first turn, prefix the prompt with the system prompt in `<instructions>…</instructions>`. Events: `thread.started` → sessionId; `item.completed` with `agent_message` → append text; `item.started` `command_execution` → step "Shell"; `file_change`, `web_search`, `mcp_tool_call` → steps; `turn.completed` → usage (input = input_tokens − cached_input_tokens, cacheRead = cached_input_tokens). Ignore `item.completed` items of type `error` that are config warnings.

**Plain-text providers:** prompt = system prompt + last 20 messages + new message. Stream stdout lines as text, stripping ANSI codes. Gemini: `gemini -p <text> [-m model] [--yolo when full]`; OpenCode: `opencode run <text>`.

**System prompt** (all providers): agent name and title, summary, current date and time in the configured timezone, workspace path, the user's instructions, saved memories as bullets, the list of connected apps (Claude only), a line telling Claude to call `save_memory` for lasting facts. For non-Claude providers, append assigned skill bodies under "## Skills".

**Environment for every run:** the person's environment, plus `CREWBASE_AGENT_ID`, the account folder variable, the provider API key if set, and every vault item as `CREWBASE_SECRET_<NAME>` (name uppercased, non-alphanumerics → `_`).

**Lifecycle**
- Insert the user message, then an assistant message with `meta.streaming = true`. Update it at most every 400 ms while streaming and once at the end.
- If the agent's provider changed since the thread started, clear `sessionId` (no cross-provider resume).
- Stop sends SIGTERM; status `stopped`; content "_Stopped._" if empty.
- Record a `run` row with tokens, cost, model, account, source and the names of assigned skills.
- Errors: show the last 4 lines of stderr under the reply.

### 7.3 Agents and Chat
- **Agents list** (left column): avatar, name, last message preview, relative time, "Working…" while a run is active. Search box searches thread titles and message text. "+" creates an agent and opens its settings.
- **Chat:** header with the agent's main chat tab, side-thread tabs, "+" and ▾ (7.3.2), model chip, settings button. Messages: user bubbles right, agent replies left with Markdown (headings, lists, code blocks, tables, links). Under each reply: "N steps" disclosure, relative time, duration, model. Typing indicator while waiting. Composer: auto-growing text field, Return sends, Shift-Return new line, attach button and drag-and-drop (files copy into `uploads/` and are listed in the prompt), Send turns into Stop while running.
- **Agent settings** (inspector panel): see 7.3.4.

### 7.3.1 Chat List: Filter, Sort, Row Menu and New Menu
- **Filter button** (funnel icon) between the search field and "+" opens a popover with two groups whose choices combine: **All Chats / Agents / Channels** (one always selected) and **Unread / Working** (optional; clicking the selected row turns it off). Each row shows how many chats it would show combined with the other group's choice. When a filter is active the funnel gets a small accent dot and a **Clear Filters** row appears at the bottom. **Sort Chats ›** opens **Manual**, **Recent Activity**, **Unread in a Group** (default) and **Unread First in Spaces**. Filter and sort persist.
  - Manual: drag rows to reorder them; the order persists per space section (`listOrder`). While dragging, a dashed **Drag Here to Pin** zone appears at the top of the list; dropping there pins the chat. Dropping an agent on a space header moves it (with the existing confirmation); a channel just changes space.
  - Unread in a Group: an **Unread N** section at the top, then recent activity. Unread First in Spaces: within each space section, unread first, then recent activity.
  - Pinned chats always show as a row of large avatar tiles (name under them) at the top, whatever the sort. Hidden chats sit in a collapsed **Hidden (N)** group at the bottom.
- **"+" is a menu**: **New Space** (the New Space sheet), **New Channel** (space defaults to the one the list shows) and **New Agent** (in the shown space; Personal when All Spaces is shown). No folders: client spaces group chats.
- Channels sit in the list next to agents, inside their space's section, with two overlapping member avatars (no "#" in the name; the "#" badge didn't read cleanly at 34 pt), the last message preview and its time.
- An agent's row shows its **main chat's** latest message and time; side threads don't change it. A chat with unseen replies shows a dot; opening it shows a thin **NEW** divider above the first unseen reply.
- **Row menu** (right-click a row or a pinned tile; the app's own menu panel, not the system context menu), in order: **Pin / Unpin**, **Mark Unread / Mark Read**, **Mute Agent / Unmute Agent** (no notifications from it; no other mark), **New Thread**, **Open in New Window**, **Move To** (client spaces plus Personal, checked on the current one; shown as a labeled group inside the menu, since the design system's menus have no submenus), **Edit Agent** (settings inspector), **Duplicate Agent** ("<Name> Copy": settings, instructions, skills, memories and workspace files, no chats; it opens on "<Name> is ready." with its description), **Hide Agent / Show Agent** (a toast "<Name> is hidden" with Undo), a divider, **Delete Agent…**. Channel rows get Pin, Mark Unread, Mute Channel, Open in New Window, Move To, Channel Settings, Hide Channel and Delete Channel…. The **hover ▾** on an agent row opens a thread list instead: New Thread, then the agent's side threads with their times.
- **Delete Agent / Delete Channel** confirm first ("This removes the agent and its Crewbase chats. Its memories, routines and workspace are deleted. Usage history is kept."). The row then disappears at once and a toast "<Name> deleted" offers **Undo** for 8 seconds; the delete is committed when the toast ends or the app quits.
- **Open in New Window** opens that chat (agent or channel) in its own window: the title strip with the chat's name, then the chat (header, tabs, messages, composer), with no rail or list. Several can be open; opening the same chat again brings its window forward. Rows of chats open in a window show a small window icon after the name.

### 7.3.2 Thread Tabs
- The chat header shows the **agent's main chat tab** (avatar and name), then its **open side threads as tabs** (branch icon, title cut to about 14 characters; hovering shows a ✕ at the tab's leading edge), then **"+"** and **▾**. ✕ only hides the tab; the thread stays in ▾. When the header is too narrow, the tabs that don't fit are hidden (they stay in ▾) and the active tab always shows.
- **"+"** (and ⌘T, ⌘N) opens a draft **New Thread** tab; nothing is saved until the first message is sent, and the thread is then titled after it. **▾** lists New Thread, then every side thread newest first with its time ("9:47 AM", or a date when older); task, routine and workflow threads keep their source tags there. Choosing one opens it as a tab, or focuses its tab.
- Open tabs and their order persist per agent (`openTab`), and each agent reopens on the thread last viewed (UserDefaults). ⌘T new thread tab, ⌘W close tab (on the main chat it closes the window), ⌃Tab / ⌃⇧Tab next and previous tab.
- The composer placeholder says "New thread with <Agent>" on a draft and "Message <Agent> in this thread" on a saved side thread.

### 7.3.3 Channels
A channel is one shared chat with several agents, for asking a group (a client's crew) at once.
- **New Channel sheet** (create only): **Channel Name** ("Ex: Project Falcon"), **Space** (defaults to the space shown in the list), **Add Agents**: a search field and a checklist (checkbox, avatar, name, summary on the same line), 2 to 8 agents; the first one picked is the lead. **Create** stays disabled until there is a name and at least 2 agents.
- **Channel Settings** is a panel on the right (like agent settings), opened from the header's avatars, ▾ or settings button: the member avatars; **Name**; **Title** ("Describe what this channel does"); **Instructions** ("What will this channel work on?", added to every member's channel preamble); **Space**; **Keep Memories in This Channel** (on: `save_memory` in a channel run stores a channel memory, which only that channel's runs read; channel memories are passed in the channel preamble); **Memories ›** (list, add, delete); **New Conversation** (Start: every member's channel session is cleared and its stored turns removed, a divider marks the channel, and the messages stay visible); **Delete History** (Delete, with confirm: the messages go and the members forget them); **Members** (avatar and name; the lead has a crown, and the crown on another member makes it the lead; remove on hover, blocked below 2 members; **Add Member** opens an agent picker); **Delete Channel…** (confirm, then Undo toast as in 7.3.1). Deleting a channel removes its messages, memories and its agents' channel threads.
- **Chat:** the header shows the two overlapping member avatars, the name and the member count (or title), ▾ (Channel Settings, New Conversation, Open in New Window, Delete History…, Delete Channel…), the space name and the settings button. The person's bubbles are on the right, with mentions drawn as chips with the agent's avatar and a quoted line above when replying. Each agent reply is on the left with that agent's avatar and name in its color, a meta line (time, duration, model) and steps. Hovering a reply shows ↩ **Reply** and ⋯ (**Reply**, **Copy Message**, **Delete**: removes that channel message only, with an Undo toast). A centered system line **"Assigned to A and B · 09:32"** appears only when the lead hands a message on. Typing "@" opens a suggestion list: **Everyone** ("Each agent in this channel answers"), then each member (avatar, name, summary, "Agent"); ↑↓ move, Tab or Return picks. The Reply bar shows "Replying to <Name>" with the first line and ✕; the placeholder becomes "Reply…". Attachments aren't offered in channels in this phase.
- **Routing:** a reply to an agent's message goes to that agent; **@Everyone** (or @all) to every member; **@Name** mentions to those members. Anything else goes to the **channel lead**, which runs with a lead preamble (the members with their titles; "answer it yourself, or, if it's meant for other members or for everyone, make your reply's FIRST line exactly `ASSIGN: Name, Name` or `ASSIGN: everyone` and write nothing else"). A first line `ASSIGN:` is hidden: the "Assigned to" line is added and those members run (the lead too if it named itself; unknown names are ignored; if none are left, the lead's reply is shown). Otherwise the lead's reply is its answer. There is no separate router model call.
- **Replies:** each member runs as itself (its provider, model, account, instructions, memories, skills, apps, workspace) in its own thread for that channel (source `channel`, `channelId` set, resumed across turns). Its prompt adds a channel preamble: the channel name and title, the members, "Reply only for yourself, briefly; don't speak for other members", the channel instructions and memories, and the channel messages it hasn't seen yet (since the last message delivered to it, after the latest New Conversation) as "Name: text" lines, at most the last 30. Members run in parallel within the agents-at-once limit; each reply appears when it finishes, with a "<Name> is working…" row per member until then. Stop (and ⌘.) stops every run in the channel.
- Channel threads don't show in the agent's own tabs, ▾, search results or list preview. Runs are recorded with source `channel` (Usage › Source shows "Channel"). A deleted agent leaves its channels; the channel keeps its history and, below 2 members, shows "Add a member to keep going".
- Tasks, routines, workflows and the dock stay agent-only in this phase.

### 7.3.4 Agent Settings
The inspector is grouped like OpenBot's. Rows with "›" push a sub-page inside the inspector (back arrow, centered title). Top to bottom:
- **Header:** avatar (emoji and color, edit badge), **Name**, **Title** (placeholder "Describe what your agent does"), **Description** (the summary field).
- **Brain**
  - **Model:** provider (installed only), model, effort, account; one row that opens a popover.
  - **Backup Models ›** Intro "When <model> reaches its usage limit before <Agent> starts to write, <Agent> asks you which model to use." **Ask before Switching** toggle (default on). **Order** list: "+ Add Backup Model" (provider, model, account), drag to reorder, remove. Footer "When a usage limit stops <Agent> after it starts to work, <Agent> continues the same work on the first available model in the order. It goes back to <model> when the limit ends, or 10 minutes after a provider error." Behavior: when a run fails on a usage or rate limit (reuse the Pool Accounts limit detection), if the run produced no text and Ask before Switching is on, show an inline chat card "<model> hit its limit" with one button per available backup and Cancel; otherwise retry on the first backup in order whose account is under 90% (usage-ring data), resuming the same work in a new session with the last request and a one-line note of what happened. The reply shows "Switched to <model>" under it. The agent returns to its own model after the limit's reset time, or 10 minutes after a provider error.
  - **Chat Color ›:** 12 swatches plus None and a hex field. Colors the person's bubbles in this agent's own chats (not channels). Bubble text switches between dark and light to keep 4.5:1 contrast.
- **Knows:** Instructions ›, Memories ›, Skills ›, Files › (as before).
- **Does:** Routines › (as before); **Usage ›** opens Usage filtered to this agent; **Apps ›** shows "All Agents" and opens Marketplace › Apps.
- **Rules**
  - **Permissions ›:** Standard or Full Access (as before).
  - **Folders ›:** a note on what the access level allows; **Always Included**: Workspace and Shared (`~/Crewbase/Shared`, created on demand, readable and writable by every agent) with paths; **Added**: "+ Add Folder…" (open panel), remove; **Excluded**: "+ Exclude Folder…", remove. Added folders and Shared go to Claude as `--add-dir <path>` and to Codex as `--add-dir <path>`. Excluded folders are listed in the system prompt as off-limits; for Claude also as `--disallowedTools` `Read(<path>/**)`, `Edit(<path>/**)`, `Write(<path>/**)`.
  - **Advanced ›**
    - **While Working:** App Default, Queue, or Steer (app default in Settings › Agent Defaults, initially Queue). Queue: a message sent during a run waits and runs after it (today's behavior). Steer: stop the current run and resume the same session at once with the new message, prefixed "(The person added this while you were working:)".
    - **Working Directory:** path, Reveal in Finder.
    - **New Chat** (Start): "The agent starts fresh and can still look up this chat when it needs to. Its setup stays." Clears the main thread's session and inserts a divider; earlier messages stay readable and searchable with `search_threads`.
    - **Delete History** (Delete, confirm): "The messages of this chat go, and the agent forgets them. Its setup stays."
    - **Agent Starts New Chats** toggle: "Let the agent start a new chat when its chat gets long. It saves notes first." When the main thread's last run reported more than 150,000 input plus cache tokens, the next send first asks the agent (same session) to save a short summary with `save_memory`, then starts a fresh session with a divider "Started a new chat to keep things fast".
    - **Show the Plan before Long Tasks** toggle: adds a system-prompt rule to post a short plan and wait for a go-ahead before multi-step work.
- **Notify Me ›:** All Activity (default), Needs Me (replies that end with a question, tasks that reach Needs You, approvals), Nothing. Mute in the row menu sets Nothing; Unmute sets All Activity.
- **Pin to Dock**, then **Delete Agent** at the bottom.

Settings › General gains a **Notifications** section: Desktop Notifications, Show Message Preview, **Send Test**, Play a Sound When a Task Finishes (None, or a few system sounds).

**As built in Phase 11 (deviations and details):**
- Claude deny rules use the absolute-path form `Read(//<path>/**)` (likewise `Edit`, `Write`): in Claude Code's permission syntax a single leading `/` is relative to the settings file, so `//` is needed for a path from the filesystem root.
- `codex exec resume` has no `--add-dir`; resumed Codex turns pass the same folders as `-c sandbox_workspace_write.writable_roots=[…]` (skipped with Full Access). New Codex sessions use `--add-dir`.
- The board puts **Notify Me** inside the Rules card, so Rules holds Permissions, Folders, Advanced and Notify Me. The **Space** picker moved from the main page into Advanced.
- A backup continues in the same reply (one message and one `run` row, recorded with the backup's model), and keeps its own CLI session per thread, so the agent's own session is untouched and resumes when it returns. The agent returns at the limit's reset time; when a limit has no known reset it returns after 10 minutes, like a provider error. Provider errors (overloaded, 5xx) also switch, without asking.
- The limit card is offered only in an agent's own chats; tasks, routines, channels and workflows always switch.
- Queue now really waits: a message sent during a run shows as "Queued" above the composer (removable) and is sent when the run ends. The composer's Return sends while a run is going; the helper line says whether it queues or steers.
- New Chat and Delete History act on the agent's main chat. The new-chat divider is a `message` row with role `system`.
- The "In the Chat" card on the board is the chat's limit card, not part of the Backup Models page.

### 7.3.5 Polish from Phase 10
- Menu and popover rows never wrap: long values shrink or truncate ("Unread in a Group", "Reveal Workspace in Finder").
- Channel replies never start with the agent's own name; strip a leading "<Name>:" before saving.

### 7.3.6 Rich Messages and Attachments (Phase 12)
- **Rendering (agent replies and the person's own messages):**
  - Code blocks: header with the language and **Copy**, line numbers, syntax colors.
  - Tables: grid with **Copy as Markdown** and **Copy as CSV**.
  - LaTeX math, inline and display.
  - Mermaid diagrams (flowchart, sequence, xychart, pie and the rest), drawn offline in a small web view with Crewbase's palette, with **Preview / Code / Copy / Expand**.
  - Images: remote and local, full width, rounded. Clicking opens a viewer with zoom, download and close.
  - Links as chips with the site's icon.
  - Checklists, blockquotes, and the Markdown in the person's own bubbles.
  - Raw HTML stays text.
- **Composer:**
  - ⌘V pastes images, which become a thumbnail (✕ on hover) plus an inline chip ("image.png 173 KB").
  - Attach and drag-and-drop show the same thumbnails and chips, keeping the real file name.
  - The **+** menu holds: **Attach Files**, **Use a Skill** (types `$` and opens a skill picker), **Side Question**, and **New Chat** (main chat only).
  - Typing `$` anywhere opens the skill picker.
- **Sent attachments:** images show above the bubble, with Download and Expand on hover. The bubble keeps the chip.
- **Agent files:** a tool-server tool `attach_file(path)` shows a file the agent made as an image card or file chip under its reply. Clicking a chip opens a **preview tab** in a right-side pane, with Open Externally, Download and Reveal.
- **Side Question:** a right-pane tab, "Ask about this chat". The agent reads the chat to answer; nothing there goes back into the chat.
- **Message actions** (agent and user messages; hover row: React, Reply, ⋯, "N steps · duration ›"):
  - **Reply** (quotes the message).
  - **Copy Message**.
  - **React ›**: 14 emoji. A reaction shows as a badge and is also sent to the agent as a short message quoting the reply. The agent may react back, through a tool-server tool `react(message_id, emoji)`.
  - **Send to Channel ›**: the channels this agent is in. Posts the message there as quoted context from this agent.
  - **Pin**: adds the message to **Pinned Messages**, a header button with a dropdown of sender, time and text.
  - **Branch from Here**: a new side thread holding a copy of the chat up to that message, then a "Branched from <Agent>" divider. It continues with that context, through a new session seeded with a transcript.
  - **Mark Unread**.
  - **Delete**, with Undo.

**As built in Phase 12 (deviations and details):**
- Mermaid runs in one hidden `WKWebView` (the bundled script inlined into a string page, a content rule list blocking http(s), ws, ftp, file, blob and data loads, navigation cancelled) and each diagram is shown as a snapshot image sized to the drawing (the SVG is cropped to its bounding box). A live web view per diagram was heavy for long chats, and images also show in debug snapshots. Diagrams draw as code while a reply streams.
- Syntax colors come from a small in-house tokenizer (keywords, types, strings, numbers, comments for common languages), not a package.
- Inline math and link icons render through MarkdownUI inline images; a link alone on its line becomes the full chip. Favicons come from `https://<host>/favicon.ico` only (cached on disk); remote images load over https only, local ones only from the agent's workspace and Shared.
- `attach_file` and `react` are Claude-only, like the rest of the tool server. `react(emoji, message_id)` takes one of the 14 palette emoji; `message_id` is optional and defaults to the person's latest message in the run's chat (runs pass `CREWBASE_THREAD_ID` and `CREWBASE_MESSAGE_ID`). Paths for `attach_file` must resolve inside the agent's workspace or Shared.
- The person's reaction note ("Reacted 👍 to: …") is stored as a user message with kind `reaction` and drawn as a small line, not a bubble. Reacting to one's own message only adds the badge.
- Codex gets pasted and attached raster images as `codex exec -i <path>` (also on resume); Claude reads them from the listed paths. A paste with text on the pasteboard pastes the text.
- The pasted chip shows the saved name (`pasted-<timestamp>.png`) rather than "image.png".
- Send to Channel opens a small dialog with an optional note: without one the share is just posted; with one it is routed like any channel message.
- Side Question threads (source `side`) are temporary: they are removed when the tab closes and at launch, stay out of tabs, lists, search and the thread tools, and their runs count as `chat` in Usage (older builds sharing the database don't know `side`).
- Branch from Here copies messages (and attached files) but not reactions or pins; the seed transcript is cleared once the branch has its own session.
- `$` lists every installed skill (assigned ones marked); a picked `$slug` adds that skill's instructions to the prompt.
- Agent-attached files show in agent chats only; channels don't show them this phase. No licenses screen exists yet, so Mermaid's license ships next to the script.

### 7.4 Tool Server (MCP)
Launched as `Crewbase --mcp-server` with `CREWBASE_AGENT_ID`. Opens the same database read-write and the Keychain read-only.
- `save_memory(text)`: refuse when the agent has `memoriesPerAgent` memories (default 256).
- `list_memories()`, `forget_memory(id)`.
- Thread tools (the running agent's own threads only, channel threads included): `list_threads(limit)` (id, title, source, updated), `search_threads(query, limit)` (matching messages with thread ids), `read_thread(thread_id, limit)` (latest messages as "role: text"). Read-only. Claude's system prompt says to use them when the person refers to another chat.
- A channel run also gets `CREWBASE_CHANNEL_ID`; with the channel's Keep Memories on, `save_memory` saves to the channel and `list_memories` / `forget_memory` include the channel's memories.
- App tools, registered only when the app is connected:
  - GitHub: `github_list_repos`, `github_list_issues(repo, state, type)`, `github_create_issue(repo, title, body)`, `github_comment(repo, number, body)`
  - Slack: `slack_list_channels`, `slack_read_channel(channel, limit)`, `slack_post_message(channel, text)`
  - Notion: `notion_search(query)`, `notion_read_page(page_id)`, `notion_create_page(parent_page_id, title, content)`
  - Jira: `jira_search(jql, limit)`, `jira_get_issue(key)` (summary, status, assignee, description and recent comments as text), `jira_create_issue(project, issue_type, summary, description)`, `jira_comment(key, body)`, `jira_transition(key, status)` (moves to the named status through the issue's available transitions). Create, comment and transition only when the person asked.
  - Gmail: `gmail_search(query, limit)`, `gmail_read(id)`, `gmail_create_draft(to, subject, body)`. Never send. When the agent has several Gmail accounts, each tool takes an optional `account` (email) and its description lists the accounts; the oldest is the default.
  - Google Calendar: `gcal_list_calendars()`, `gcal_list_events(calendar_id, time_min, time_max, query, limit)`, `gcal_free_busy(time_min, time_max, calendar_ids)`, `gcal_create_event(title, start, end, …)`, `gcal_update_event(event_id, …)`, `gcal_delete_event(event_id)`. Scopes `calendar.readonly` and `calendar.events`; writes only when the user asked, and guests are emailed only with `notify`. Takes `account` like Gmail.
  - Google Chat: `gchat_list_spaces(limit)`, `gchat_read_space(space, limit)`. Read-only (user auth, `chat.spaces.readonly` and `chat.messages.readonly`); takes `account` like Gmail.
Port request shapes from `reference/web/server/apps.js`.

### 7.5 Tasks
- Box at top: agent picker + "What do you want done?" field. Enter creates a task: new thread (source `task`), queued run.
- Status flow: `waiting` (queued) → `working` → `needs_you` (finished, unread) → `done` (opened). Errors → `failed`; stopped → `stopped`.
- Groups in order: Needs You, Working, Waiting, Failed or Stopped, Done. Row: status dot, prompt, one-line summary of the reply, time, agent avatar, remove (stops if running).
- Clicking a row marks it done and opens its chat.
- Sidebar badge and Dock tile badge show the Needs You count. Post a notification when a task reaches Needs You or Failed.

### 7.6 Schedule (Routines)
- Month calendar (6 rows × 7 days) with previous, today and next. Shows each routine's upcoming runs and each past run with a check mark, time and its note in a handwritten-style accent font.
- "Create Routine" sheet: name, agent, frequency (every hour / every day / weekdays / every week + weekday / every month + day 1–28), time, instruction, "Stay Silent When Nothing's New" (agent may reply `[[no-update]]`, run marked silent), Active. Existing routine sheet adds Test Run, Delete and the last 6 runs (click opens the chat).
- Scheduler checks every 20 seconds. A run whose slot is more than 1 hour in the past (app was closed) is skipped and rescheduled. Set `nextRun` before starting so a slot never runs twice.
- Note = first 160 characters of the reply, Markdown stripped; "Nothing to report." when silent; "Failed: …" on error.
- Routines run while the app is running, including with the main window closed (menu bar mode).

### 7.7 Workflows
- List view: cards with name, last edited, last run status, next scheduled run; New Workflow; delete.
- Editor: custom SwiftUI canvas with pan, zoom, dot grid, draggable nodes, curved connectors drawn between ports, connect by dragging from an output port to an input port, select and delete, minimap optional.
- Node types: Trigger (manual, schedule, webhook), Prompt (text with `{{input}}` and `{{trigger}}`), LLM (one tool-less Claude call: `claude -p … --output-format json --tools "" --setting-sources "" --strict-mcp-config --no-session-persistence`), Agent (runs an agent in a new thread, source `workflow`), Condition (contains / does not contain / is empty; Yes and No outputs), Approval (pauses), Output.
- Toolbar "Add Node" menu grouped Inputs / Steps / Flow. One trigger per workflow. Inspector on the right edits the selected node. Autosave 500 ms after changes.
- Engine: port `reference/web/server/workflows.js` (queue walk from the trigger, inputs = joined outputs of finished parents, condition branches by output id, approval stores state and resumes, 100-step loop guard).
- Runs panel: each run with status, trigger and per-step log; "Open Chat" for agent steps; Approve / Reject for waiting runs. Nodes outline in green / amber / red by the latest run's step status.
- Webhook trigger: a local HTTP listener on `127.0.0.1:4317` (Network framework). `POST /hooks/workflows/<id>` with a JSON body starts the run.

### 7.8 Usage
- Filters: agent, metric (Cost / Tokens), range (7 / 30 / 90 days), refresh.
- Header: total cost (Claude cost only), run count, cost or tokens per provider, note that non-Claude runs show tokens only.
- Daily bar chart (Swift Charts) with hover value.
- Totals: input, output, cache reads, cache writes, runs.
- Breakdown table with segmented control: Model, Agent, Day, Skill, Source. Columns: name, runs, cost, share (bar + percent), tokens. Skill breakdown counts a run toward every skill assigned at run time.
- Exclude `test` runs.

### 7.9 Library
- Left: All Files, Recent (7 days), Uploads, then each agent with file counts. Search.
- Grid (thumbnail or file-type label, name, agent, time) and list view (name, agent, folder, size, modified, delete).
- Preview sheet using Quick Look (`QLPreviewView`), plus Open, Reveal in Finder and Download/Export.
- Upload button and drag-and-drop into an agent's `uploads/`. Hidden folders (`.claude`) are excluded.

### 7.10 Marketplace
- **Apps:** Gmail, Google Calendar, Google Chat, Slack, Jira, Notion, GitHub, grouped Productivity / Documents / Coding. Each app can be connected Globally and/or per client space (a "Connect For" picker in the sheet: Global or a space). Connected rows show where, e.g. "Global · jbacule" and "Acme · acme-bot". Gmail, Google Calendar and Google Chat can connect several accounts in the same scope (one row per account, unique on app, scope and lowercased email); the Connect sheet lists the scope's accounts, each with its own Disconnect. A space's own accounts replace Global's for that app. Connect sheet shows setup help, fields, and "Saved only in your Mac's Keychain. Agents get tools for: …".
  - GitHub: personal access token, verified with `GET /user`.
  - Slack: bot token `xoxb-…`, verified with `auth.test`.
  - Notion: integration secret, verified with `GET /v1/users/me`.
  - Jira (Cloud): site URL (`https://<name>.atlassian.net`), account email and an API token from id.atlassian.com › Security › API tokens. Basic auth (email:token) against REST API v3, verified with `GET /rest/api/3/myself`. Descriptions and comments are sent as Atlassian Document Format built from plain text, and read back as plain text. Jira Server/Data Center is out of scope for v1.
  - Gmail: OAuth "Desktop app" client (client ID + secret). Sign in with `ASWebAuthenticationSession` or a loopback listener on `127.0.0.1` with PKCE; scopes `gmail.readonly`, `gmail.compose`, `userinfo.email`. Store refresh token; refresh access tokens as needed.
  - Connected apps show the account and Disconnect.
- **Agents:** catalog of 7 ready-made agents (featured cards and category rows) from `reference/web/server/catalog.js`. "Add" creates the agent with its instructions and skills and opens it.
- **Skills:** "Your Skills" (installed, with agent counts; open to view, edit or delete) and the catalog of 10 skills by category. "Add" can assign to an agent. "Create Skill" (name, description, Markdown instructions). Search field also accepts a GitHub link to a `SKILL.md` or skill folder and imports it (convert to raw.githubusercontent.com, parse front matter).
- **Skill delivery:** for Claude agents write assigned skills to `<workspace>/.claude/skills/<slug>/SKILL.md` (front matter with name and description) before each run and remove unassigned ones; other providers get skill bodies in the system prompt.

### 7.11 Settings
A panel over the main window (a "Settings" header with a close button, the window dimmed behind it), opened with ⌘, or the rail's gear. Esc, the close button or a click outside closes it; a dialog inside Settings closes first.
- **General:** workspace name, data folder (Reveal in Finder), launch at login (`SMAppService`), show menu bar icon.
- **Providers:** default provider; installed providers with version, path, sign-in state and agent count; missing providers with install hints; Check Again. Provider detail: accounts (add, rename, remove, default, pool toggle for Claude), API key (Keychain), runtime version and path, "Use My Claude Code Setup" (Claude), default model, model visibility toggles, Test Connection.
- **Agent Defaults:** timezone, threads at the same time (no limit, 1, 2, 3, 4, 6, 8).
- **Memory:** memories per agent (32–512), explanation.
- **Vault:** items (name, type, env var name), New Item sheet, delete. Values only in Keychain.
- **Dock:** show dock, auto-hide (on by default: the tab slides off the edge, leaving a 3 pt strip, until the pointer touches that edge), edge (left/right), pinned agents order, global hotkey (default ⌥⌘Space).

### 7.12 Screen-Edge Dock
- A borderless `NSPanel` (`.nonactivatingPanel`, level `.floating`, `collectionBehavior` `.canJoinAllSpaces` and `.fullScreenAuxiliary`, `hidesOnDeactivate = false`) attached to the right (or left) screen edge of the screen with the pointer.
- Collapsed: a tab with a curved, notch-like outline that blends into the screen edge, showing pinned agent avatars (max 6) and a "+" button. Status dot per avatar: amber while working, accent when a reply waits.
- Hover enlarges slightly. Drag the tab vertically along the edge; remember the position.
- Clicking an avatar slides out a quick-chat panel (about 380 × 520 pt) attached to the tab, showing that agent's most recent chat with the same composer as the main window. "+" opens the same panel with an agent picker and a new chat; Command-Return sends as a background task instead.
- Esc, the hotkey, or clicking elsewhere collapses it. The panel must accept keyboard input without activating the whole app's main window.
- Optional later: a pill under the camera notch showing running agents.

### 7.13 Client Spaces
A space groups the agents for one client and holds what they share. Every agent is in exactly one space or in Personal (no space).

**Space settings** (a page opened from the space header's ••• menu or Settings › Spaces):
- Name, color (8 swatches), SF Symbol icon.
- **Client Brief:** Markdown shown to every agent in the space, inserted in the system prompt after the agent's own title and before its instructions, under "## Client: <name>".
- **Shared Memories:** list, add, delete. Every agent in the space receives them under "## What you know about <client>". The tool server adds `save_space_memory(text)` for agents in a space; the system prompt tells the agent to use it for facts about the client and `save_memory` for facts about the person. `memoriesPerAgent` also limits each space.
- **Default Account per Provider:** new agents created in the space use it; existing agents keep their choice. An agent's own account choice wins over the space default.
- **App Connections:** connect apps for this space only (e.g. the client's Jira site and GitHub token), with a per-app "Only Use This Space's Connection" switch that turns off Global fallback. See 7.10.
- **Folder:** shows `~/Crewbase/<space-slug>/` with Reveal in Finder.
- **Archive Space** hides it and its agents from lists and pauses its routines and scheduled workflows. **Delete Space** works only when it is empty; otherwise offer to move its agents to Personal first.

**Agents list**
- A space switcher at the top of the agents column: All, each space (color dot and name), Personal. The choice persists and also scopes the dock's "+" new chat.
- In "All", agents are grouped under collapsible space headers (icon, name, agent count, ••• menu with New Agent in Space, Space Settings). Personal comes last.
- Drag an agent onto a header to move it; also "Move to Space" in the agent's context menu and agent settings. Moving asks to confirm, moves the workspace folder, keeps chats, and keeps agent memories private (space memories stay with the space).
- New agents (⇧⌘N, "+", Marketplace "Add") go into the selected space.

**Elsewhere**
- Each agent shows a small space color mark next to its avatar in the chat header, dock, Tasks, Schedule pills and Usage.
- Tasks, Schedule, Workflows list, Library and Usage get a Space filter (All, each space, Personal), defaulting to the agents list's current choice.
- Usage gains a Space breakdown tab and the Space filter. Runs store `spaceId` at run time, so moving an agent later does not rewrite history.
- Workflows may optionally belong to a space, for filtering.

**Tool server and apps**
- An agent's app tools come from its space's connections first, then Global connections for apps the space has not connected (unless fallback is off for that app).
- The system prompt lists the apps the agent can actually use with their account (e.g. "Jira: acme.atlassian.net").

### 7.14 Usage Rings in the Sidebar
- At the bottom of the sidebar rail, above Marketplace and Settings, show one ring per signed-in account (Claude accounts first, then ChatGPT), separated from the bottom icons by a thin divider.
- Each ring is a circular gauge around the provider's mark. Fill = share of the account's short-window limit used (Claude: the 5-hour window). Color: green below 70%, amber 70–89%, red 90% and above. Unknown usage shows an empty gray track.
- Hover (or keyboard focus) shows a popover: provider and account, 5-hour and weekly limits as labeled bars with percentages, time until the next reset, and the number of agents using the account.
- Click opens Usage filtered to that account.
- Data source, Claude: the latest `rate_limit_event` from any run on that account (`rate_limit_info.unifiedWindows.five_hour` and `.seven_day`: `utilization` 0–1 and `resetsAt` Unix seconds), stored per account with its timestamp. Values older than the reset time are treated as 0.
- Data source, ChatGPT: check Codex's JSON events and `codex` status output for rate-limit data on the installed version (Phase 2). If none is exposed, show the ring as gray with "Usage limit not reported by Codex" in the popover.
- VoiceOver label: "<Provider>, <account>: <N>% of 5-hour limit used".
- The same data drives account pooling (7.1) and the bars in Settings › Providers.
- When a space is selected in the agents list, rings for accounts that space uses come first.

### 7.15 Menu Bar and Background
- `MenuBarExtra` with: running agents, Needs You tasks, next routine, New Chat, Open Crewbase, Quit.
- Closing the main window keeps the app running (routines, tasks, dock). Quit is explicit.
- Notifications (`UserNotifications`) for task Needs You or Failed, routine errors and workflow approvals; clicking opens the right screen.

### 7.16 This Computer (Phase 13)
Settings gains a **This Computer** group with four pages.

- **App Behavior**
  - *Start and Quit:*
    - **Launch Crewbase at Login** (moved here from General).
    - **Restore the Last Workspace on Launch:** reopen the last area, agent or channel, open thread tabs and pop-out chat windows.
    - **Hold ⌘Q to Quit:** While Agents Work (default), Always, or Never. Holding ⌘Q for about 1 second, or pressing it twice within 1.5 seconds, quits. A single press shows a small "Hold ⌘Q to quit" overlay. With Never, one ⌘Q quits and stops every run.
  - *Background:*
    - **Show Crewbase in the Menu Bar** (moved here from General).
    - **Keep This Computer Awake:** "Routines run on time while the computer is connected to power. The display can still turn off." Uses an `IOPMAssertion` (prevent idle system sleep) while on power, held whenever a routine is scheduled within the next 24 hours or a run is active.
    - **Also on Battery** (enabled only when the previous toggle is on): "Keep the computer awake on battery power too. The battery runs down faster."
- **Dynamic Island:** a notch panel, a borderless non-activating `NSPanel` centered on the notch of each display that has one, with a pill-shaped fallback on displays without a notch.
  - *What it shows:*
    - an agent working (avatar, name, spinner);
    - an agent that needs you (question, approval, Needs You task) with a teal dot;
    - finished work (agent and the first line of its result) for a few seconds;
    - unread replies.
  - *Idle:* the Crewbase mark and a greeting when **Show Idle Island** is on; otherwise it hides when idle.
  - *Interaction:*
    - Hover expands the island into a list of current items: agent, status and time.
    - Clicking an item opens that chat; the dock's quick chat opens if the main window is closed.
    - Swiping up or Esc collapses it.
  - *Settings, Behavior:*
    - Show Status in the MacBook Notch;
    - Show Idle Island;
    - Show on Additional Displays;
    - Haptic Feedback (`NSHapticFeedbackManager` on expand and click).
  - *Settings, Size:*
    - live previews for Built-in Display and External Display;
    - **Width** and **Height** sliders (60–140%, never smaller than the notch);
    - **Reset to Default**.
  - It respects Notify Me and Mute: Nothing and Mute hide an agent's items.
- **Agent Dock** (replaces Settings › Dock):
  - **Show the Agent Dock**.
  - **Position:** Above Other Apps (today's floating panel) or In the Crewbase Window (a strip inside the main window's trailing edge, shown only when the window is open).
  - **Display:** With the Crewbase Window (default), Main Display, All Displays, or a named display. If that display isn't connected, the dock goes to the window's display.
  - **Screen Edge:** Left or Right; drag along the edge to move it.
  - **Dock Size:** a slider, 60–120%.
  - **Hide When Not in Use** (the Phase 10 auto-hide).
  - **Show a Strip at the Edge:** a thin strip stays where the dock hides, and a teal wash runs up it while an agent asks you something. When off, the hidden dock leaves no visible strip but still opens at the edge.
  - **Show Finished Work:** a small card beside the dock for 6 seconds when an agent finishes: agent, first line, Open.
  - **Show Agents with New Messages:** an agent or channel not on the dock appears on it while it has an unread reply or waits for you.
  - **Agents on the Dock:** every agent and channel with a toggle (replacing "Pin to Dock"), reorderable by drag. The Toggle Dock hotkey stays.
- **Computer Use**
  - *System Permissions:* "Permissions are managed by macOS."
    - **Screen Recording** ("Lets agents see app windows."): `CGPreflightScreenCaptureAccess`, Granted or Not Granted badge, Manage (opens the Privacy pane).
    - **Accessibility** ("Lets agents click and type."): `AXIsProcessTrusted`, with the same badge and Manage.
    - **Check Again** re-reads both.
  - *Agent tools:* a per-agent **Computer Use** toggle in Agent Settings › Permissions (off by default; shown only when both permissions are granted). When on, the tool server adds:
    - `screenshot(app?)`;
    - `list_apps`;
    - `open_app(name)`;
    - `click(x, y)`;
    - `type(text)`;
    - `key(combo)`;
    - `scroll(x, y, dy)`.
  - *Safeguards:*
    - Every action shows a "<Agent> is using your computer" pill in the island with **Stop**.
    - The agent never types into password fields (AX secure text field check).
    - Each run asks once, inline in the chat, before its first click or keystroke: Allow for This Run, or Deny.
    - Available to Claude agents through the tool server (Codex has no tool server; see As built).

**As built in Phase 13 (deviations and details):**
- **As built after Phase 15 testing:** a screenshot with `app` captures only that app's windows (with a 12 pt margin; clicks map to the cropped image); a click is refused only when the window on top at that point is Crewbase's (a Crewbase window behind the app no longer blocks it); `type` sends one key event per character, since many apps drop the rest of a multi-character event.
- **Computer Use is Claude-only**, like the rest of the tool server (7.3.6): Codex runs don't get the Crewbase MCP server, so the toggle is offered only on Claude agents. The tool server only queues each call in a `computerRequest` table and posts a distributed notification; the app (which holds the permissions) checks the gate, performs the action with ScreenCaptureKit or `CGEvent`, and writes the answer back. A call waits up to 80 seconds (the 60-second allow prompt plus the action).
- Extra safeguards found while testing: keystrokes and clicks go only to the app the run opened (`open_app`) or screenshotted, and only while it is frontmost; nothing is posted while the screen is locked; Crewbase never operates its own windows; a full-screen screenshot leaves Crewbase's windows out. `open_app` opens through Launch Services (a plain `activate()` can be ignored). When macOS lists no displays to ScreenCaptureKit, `screenshot(app:)` captures that app's main window instead.
- The island's "<Agent> is using your computer" pill stays for 8 seconds after the last action and shows even for a muted agent (it is a safeguard). Notify Me › Needs Me shows working and needs-you items only; Nothing and Mute hide everything else.
- **Display › All Displays** means the dock follows the pointer to whichever display it's on (one dock, as before Phase 13), not a copy on every display.
- **In the Crewbase Window** attaches the dock's panels to the main window as child windows on its trailing (or leading) edge, below the title strip; hidden, it leaves a 4 pt strip inside the window.
- Channels on the dock open in the main window; the quick chat stays agent-only. The inspector's Pin to Dock became **Show on the Agent Dock**, the same switch as the Agents on the Dock list. `pinnedToDock` is still written for older builds sharing the database.
- **Show Status in the MacBook Notch** governs the built-in display; on a Mac without one it governs the menu bar display's pill. Esc collapses the island only while Crewbase is active (a global key monitor would need Accessibility).
- Hold ⌘Q is a local key monitor in front of the menu: Quit from the menu bar, the app menu clicked with the mouse, and restart or shutdown quit at once.
- Keep This Computer Awake is on by default and uses `PreventUserIdleSystemSleep`. General lost its Background card (Launch at Login and the menu bar icon moved to App Behavior).

### 7.17 Agent Dock Fixes (Phase 14)
An end-to-end check of the screen-edge dock (7.12, 7.16) with the debug build, headless (the Mac's screen was locked), plus two Phase 12 fixes. Findings, then what changed:

| Area | Finding | Fix |
|---|---|---|
| Tab layout | Worked: flush with either edge at 60–120% (38, 60 and 72 pt wide), hidden frames leave 7 pt on screen (4 pt clear inset + 3 pt strip). | Unit tests on fake screens for every display choice and edge. |
| Hide timer and slides | A plain `setFrame` let a hide slide still running finish after the dock opened (hotkey during the 0.18 s slide), leaving the tab off screen beside an open panel. A pending hide also survived opening. | The tab always moves through a zero-length animation when not sliding; opening cancels the pending hide. |
| Layout passes | Every observed change laid out twice; macOS posted dozens of screen-parameter notifications a second while the main window first drew (85 layouts in 5 s). | One layout per change; screen changes lay out only when a display's frame really changed (0 layouts idle, 1 during a streamed reply). |
| Follow-pointer timer | Ran every second for the app's life, in every placement, even with the dock off. | Runs only for Above Other Apps on All Displays, shown and collapsed (checked: on with All Displays, off otherwise). |
| Strip wash | A 30 fps SwiftUI timeline cost about 9% CPU for as long as an agent waited. | A Core Animation sweep in the render server: 0.7% (the app's idle level). Static with Reduce Motion. |
| Show the Agent Dock off | A finished-work card stayed up to 6 s after turning the dock off. | Turning it off (or the in-window dock losing its window) takes everything down. |
| Finished-work card | Opening the quick chat left the card where the panel opens. In-window, the panels were placed by a fixed 64 pt tab width. | Opening hides the card. Panels use the full tab's last size (or its width at the Dock Size). |
| In the Crewbase Window | With the window closed or minimized, the hotkey, island items and cards did nothing. | They open the chat in the main window instead (`DockPlacement.openTarget`). |
| Quick chat: Queue and Steer | Return did nothing while a reply ran. | Same as the main chat: Queue or Steer per agent, the queued list with remove, and the helper line. |
| Quick chat: attachments | Off in the dock, yet a send took files the main window had staged for that agent, unseen. Attach Files always attached to the selected agent. | Paste, drop and Attach Files in the dock, for the shown agent; the picker no longer collapses the dock. |
| Quick chat: Esc | Esc in the composer opened word completion (NSTextView) instead of closing the dock. | Esc in the composer collapses the dock. |
| Quick chat: rich content | Tables, code, math and images fit or scroll inside 380 pt. The Mermaid header squeezed Preview and Code to "Pre…" and "C…". Image and diagram Expand and file chips opened sheets on a hidden main window. Agent-attached files and pins didn't show. | Copy and Expand are icons in the dock; Expand, the image viewer and file previews move the chat to the main window first. Files, reactions and pins show (no hover actions). |
| Quick chat: header | The subtitle showed the thread title's raw Markdown. A first open could land on a task or side-question thread. | Plain text; only chat threads open. |
| Channels on the dock | Opened the main window. | Channels open in the quick chat: messages, members at work, @ suggestions, Reply bar, Stop, New Conversation, Open in Crewbase. Read while shown. The hotkey reopens the last chat, agent or channel. |
| Agents on the Dock order | Move Up/Down and drag used the shown index on the stored list, so hidden chats (archived space, hidden channel, delete waiting for Undo) shifted moves. Deleted chats were already removed. | `DockRoster.move(_:toVisibleIndex:…)` keeps hidden entries in place. |
| Show Agents with New Messages | A chat on the dock past the first six never joined with news. Muted chats joined. | Only the six shown are skipped; muted chats stay off. |
| Worked as built | Picker and new chat, sending and streaming (Claude Haiku 5.5, GPT-6-Luna), ⌘Return background task, the backup-model limit card and its switch, Chat Color, Open in Crewbase, hotkey registration (⌥⌘Space registered), multi-display choice. | — |

**Phase 12 fixes:**
- Chat list previews (agents and channels), the island, the finished card and the dock header use `PlainPreview`: headings, list and quote marks, table pipes (cells joined with " · "), code fences, image and link syntax, emphasis and math delimiters stripped, whitespace collapsed. Mermaid blocks read "Diagram".
- Mermaid pies: slices under 5% lose their in-slice label, and their legend entry gains the share ("Mars (2%)").

**Needs a real-input check** (the screen was locked): typing focus in the quick-chat composer from another app, dragging the tab, real hover reveal, the global hotkey, Attach Files from the dock, drag-and-drop onto the panel.

### 7.18 Coding Agents (Phase 15)
Any Claude agent can code: it gets a **Project** (a git repo) and **Developer** access. The design is the "Coding Agent Flow", "How a Coding Agent Starts" and "Coding with a Channel Lead" rows of the design canvas.
- **Starting:** the chat list's + menu has **New Coding Agent** (the **Builder** template: Developer access, Featured in Marketplace › Agents) and **Agent Templates…**. A new coding agent opens Agent Settings › Code to choose its project. Any agent can also become one: **Code › Project** (Choose Project Folder…, Change…, Remove). Setting a project gives a Standard agent Developer access.
- **Agent Settings › Code:** Project (name, path, current branch), **New Chats Start In** (New Worktree or Checkout), **Copy into New Worktrees** (repo-relative local files a build needs, e.g. signing settings; `.env` files are never copied or accepted).
- **Permissions:** Standard, **Developer**, Full Access. Developer runs Claude with `--permission-mode acceptEdits` and `--permission-prompt-tool mcp__crewbase__approve_command`. Every command and write outside the allowed tools goes to that tool, which allows safe ones at once and queues the rest (`commandRequest`) for an inline **Allow** card. Safe: reading the repo, building, testing, running the app and scripts, local git (status, diff, add, commit, switch, stash, rebase…) and read-only `gh` (pr view/checks/list, run view). Always asks: `git push`, `gh pr create/merge/close/edit/comment`, `gh api`/`repo`/`release`, deleting files or branches, `git reset --hard`, `git clean`, `curl`/`wget` beyond localhost, `sudo`, `osascript`, writes outside the work folder, workspace, Shared and added folders. `gh api` reads (no method, field or input flag) run; other `gh api` calls ask. The longest matching prefix wins; heredoc bodies are input, not commands. Shell structure is not a command: `for`/`while`/`if` keywords, `( … )` subshells, `{ …; }` groups and `done < file` are looked through, and wrappers (`timeout`, `env`, `command`, `nohup`) are checked by what they run. Parts are checked in order following `cd`, variables set in the same command (`SP=/tmp/x; cat > $SP/a`) are expanded, and temporary folders (the agent's scratchpad) count as inside, including `rm` of files there. Writes to `.env` files are refused. **Always Allow** saves the command's rule ("git push", "gh pr create") on the agent (Permissions › Always Allowed, removable). Stop denies a chat's waiting cards. Unanswered cards are denied after 30 minutes (`MCP_TOOL_TIMEOUT` is raised to match). Codex agents with Developer get `sandbox_workspace_write.network_access=true` and no cards. **Auto Mode** (Permissions › Developer, Claude only, `agent.autoMode`) runs with `--permission-mode auto`: Claude Code's classifier allows routine actions and blocks risky ones, anything it would still ask about reaches the same permission tool, and `--disallowedTools` denies `Edit`/`Write` on `.env` files (templates stay editable). Developer and Full Access Claude runs pass `--settings` that turn off commit and PR attribution.
- **Coding chats** are side threads (`thread.projectPath`, `workDir`, `branch`, `baseBranch`, `worktreePath`, `prURL`); they are never the main chat. The thread tabs' + becomes a menu on coding agents: **New Thread** and **New Coding Chat…**. The sheet: Project (Change…), **Where to Work** (New Worktree / Work in the Checkout), **Branch** (from the task: `fix/…` or `feat/…`, editable) and **From** (local branches), the copied files, and the task. Start makes `git worktree add -b <branch> ../<repo>-<leaf> <base>`, copies the files, opens the tab (named for the branch) and sends the task.
- **Runs** start in the chat's work folder (the agent's main chat starts in the project's checkout); the workspace is added with `--add-dir` for uploads and `attach_file`. The system prompt gets a Coding section: the repo, branch and worktree; read CLAUDE.md/AGENTS.md/CONTRIBUTING first; build and test before saying it works; check UI changes and show a screenshot; Conventional Commits with no attribution; push and PR through the Allow cards; never touch `.env`; end with a summary.
- **Dev servers and previews** (tool server, Developer and Full Access agents with a project): `start_dev_server(command, url?)` runs it through the login shell in the work folder and keeps it running after the turn (it waits up to 30 s for its URL to answer), `dev_server_logs`, `stop_dev_server`, and `preview_page(url, width?, height?)`, which loads the page off screen in WebKit and returns a PNG (saved in the workspace's `previews/`) plus console errors and the HTTP status. The chat's **coding bar** (under the header) shows the project, branch, Worktree or Checkout, the PR, a dev server pill (URL, Open, Stop), Show in Finder and **Remove Worktree…** (with or without its branch). Servers stop with Stop, Remove Worktree and quit.
- **Changes card** under a coding chat's latest reply: the commit title, the PR (number, state, checks: passing, failing, running or none, from `gh pr view`), branch → base, files changed with +/− and "not all committed", the latest commits, and **View Diff**, **Open on GitHub**, **Merge** (squash, deletes the branch on GitHub, after a confirm) or Show in Finder. A found PR is saved on the thread.
- **Plan checklist:** a run that keeps a plan with its todo tool shows it in a **Plan** card above the reply, like Claude Code's task list: a check circle for done steps, a pulsing dot for the step in progress (its active form, "Running the tests", while the run works) and a dashed circle for pending ones. It updates live (`RunEvent.plan`), is stored on the reply (`MessageMeta.plan`), stays open while the run works and collapses to "Plan · 5 of 5 Done" when it ends (click to toggle). The current step also shows in the coding bar, the island's working row and the dock avatar's tooltip. Claude's plan comes from `TaskCreate`/`TaskUpdate` (or `TodoWrite` on older CLIs; these calls are left out of the steps list), Codex's from `todo_list` items (the first unchecked item counts as in progress). Claude Code keeps its todo tools off in `-p` runs and `codex exec` leaves out update_plan, so Developer and Full Access runs set `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` (Claude) or pass `-c tools.update_plan={enabled=true}` (Codex); Developer agents' Coding prompt asks them to keep a short plan for multi-step tasks.
- **Needs You:** waiting Allow cards count in Needs You, the island (as Needs You), the dock (reply waiting and the attention list) and post a "<Agent> needs your OK" notification when the chat isn't on screen.
- **With a channel lead:** the lead's prompt names members that code ("Name (project)") and tells it to assign code changes to them. An assignment to a coding member doesn't run in its channel thread: Crewbase makes a coding chat for it (its default worktree or checkout, `handoffChannelId` set), posts "On it in a coding chat on `<branch>`" with a work card (branch, project, Working… or Round n of 3, **Open Tab**, and that chat's Allow cards), and runs it apart from the channel send. The member's final message is posted in the channel as its report; the lead then reviews it in its channel thread with the report and the branch's commits, files and diff. A first line `REVISE: <Name>` sends the rest back to the member as the next round; anything else is the lead's answer to the person. At most 3 rounds; push and PR still wait for the person's Allow.
- **As built after the second test batch:** a handoff always gets its own worktree (several can run at once, and none moves the checkout's branch). The lead writes one task line per coding member under its `ASSIGN:` line (`Name: what to do`); each member gets only its line, with the person's message for context. A lead that codes can assign work to itself; it reports and isn't reviewed. Two members reporting at once queue for the lead's review. A command that leaves the project (`cd` elsewhere, `git -C` another folder) asks, and so do shell writes outside it (redirects, `tee`, `cp`/`mv` targets, `touch`, `mkdir`; temporary folders are fine), and coders are told to stay in their repo. `sed`, `lsof`, `curl` to localhost (with or without the scheme), commands inside `$(…)` and comment lines run without asking. Merge runs `gh pr merge --squash --repo <owner/name>` outside the repo, then deletes the branch through the GitHub API, so a `main` checked out elsewhere doesn't stop it. A checkout coding chat is named for its task; Remove Worktree moves the chat to the repo's current branch.

### 7.19 Keyboard Shortcuts (Phase 16)
Settings › **Shortcuts** (page title "Keyboard Shortcuts"), right under General.
- **Work in Any App** (editable, Carbon `RegisterEventHotKey`): **Toggle Dock** (stored in the dock settings, as before; ↺ resets it to ⌥⌘Space), **Quick Ask Last Agent** (always opens the quick chat on the last agent with the cursor in the composer), **Open Crewbase** (shows and activates the main window), **New Coding Chat** (the selected agent if it has a project, else the most recently changed coding agent; with none, Marketplace › Agents), **Stop All Runs** (every running thread and channel). The four new ones start **Not Set** and are stored in the `globalShortcuts` setting; ✕ clears one.
- **Checks:** a shortcut another global action already uses is refused ("Couldn't use ⌥⇧⌘C: it's already used for Toggle Dock. ⌃⌥⌘O stays."); keys macOS uses (System Settings › Keyboard Shortcuts), keys Crewbase uses inside the app (⇧⌘N New Agent, ⌘1–⌘7…), and ⌘ or ⇧⌘ with a single key (most apps use those) are allowed with an orange warning. A failed registration keeps the old shortcut. Errors clear when a new recording starts; while recording, every global shortcut is paused so the recorder sees the keys.
- **In Crewbase / Composer / Workflow Canvas:** the in-app shortcuts, read-only (`AppShortcut.inApp`). The ⌘/ sheet lists set global shortcuts under Dock.

### 7.20 Crewbase Mobile (Phase 17): iPhone and iPad via TestFlight
A companion app for iOS and iPadOS that connects to the Crewbase running on your Mac, on the same network or anywhere else, like other agent tools' remote control. The Mac stays the host: agents, runs, files and secrets live there. The phone manages and talks.

**In scope on the phone**
- **Spaces, agents, channels and threads:** browse by space (Personal, Veritrust, GUSI…); open an agent's main chat or a thread tab; start a new thread; rename, pin, mute, mark read or unread; move an agent to another space; create a channel and change its members and lead; add an agent from a template.
- **Chat both ways:** send messages and photos to agents and channels and read replies as they stream, with Markdown, code, tables, steps, attached files and images, and reactions. Stop a run. Queue or Steer as set on the agent.
- **Needs You:** Allow cards (coding commands, Computer Use) and finished background tasks; answer Allow or Deny from the phone.
- **Coding chats:** read them with their branch and changes card; open the PR link.
- **Notifications:** a push when an agent replies or needs you (Notify Me rules apply).
- **iPad:** a split view (list on the left, chat on the right) and keyboard shortcuts for send and new thread.

**Not on the phone:** running agents, providers and accounts, the vault and API keys, Computer Use itself, editing workflows, the Library beyond attached files, and Mac settings.

**Connection (Cloudflare relay)**
- A small relay on the person's Cloudflare account: a Worker plus one Durable Object per paired Mac. The Mac opens an outgoing WebSocket to it (no ports opened on the network), and so does each paired phone. The relay forwards frames and keeps only undelivered frames, briefly.
- **End-to-end encrypted:** pairing swaps X25519 public keys; each phone and the Mac derive a shared key (HKDF) and seal every frame with ChaCha20-Poly1305 and a counter. The relay sees only room ids and ciphertext.
- **Pairing:** Mac Settings › Mobile › **Pair iPhone or iPad** shows a QR code (relay URL, room id, the Mac's public key, a one-time code that expires in 5 minutes). The phone scans it, and the Mac asks "Allow <device name>?" before pairing. Settings › Mobile lists paired devices with when each was last seen; **Remove** revokes one at once.
- **Same network:** the Mac also advertises itself with Bonjour; a phone on the same network connects straight to it with the same encryption, and falls back to the relay otherwise.
- **Mac asleep or Crewbase closed:** the phone shows the last synced lists and chats read-only with "Your Mac is offline". Keep This Computer Awake (App Behavior) keeps it reachable on power.

**Protocol (versioned JSON frames inside the encryption)**
- `hello` (versions, device), `snapshot` (spaces, agents with status and last message, channels, Needs You), `subscribe` / `unsubscribe` (one chat at a time, with its last messages), run events (`started`, `delta`, `step`, `finished`), message, reaction and thread changes, and commands (`send`, `stop`, `newThread`, `rename`, `setFlags`, `moveAgent`, `createChannel`, `updateMembers`, `addAgentFromTemplate`, `answerAllow`). Photos go up in chunks and land in the agent's `uploads/` like a Mac attachment.
- On the Mac, a **MobileBridge** service maps database observations and RunQueue events to frames and runs commands through the same model functions the Mac UI uses, so the rules (Allow cards, Queue or Steer, spaces) are identical.

**Push notifications:** the relay sends APNs pushes with generic text ("Assistant replied", "Builder needs your OK"), never message content. The APNs key is set as Cloudflare secrets (`APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`).

**App and distribution:** SwiftUI, universal (iPhone and iPad), iOS 18+, bundle `app.crewbase.ios`. The protocol and models live in a new `CrewbaseMobileKit` package used by both apps. Distributed through TestFlight (internal testing) from App Store Connect; the relay is deployed with `wrangler` from `relay/` in this repo.

**As built (Phase 17)**
- `Packages/CrewbaseMobileKit`: frames (`MFrame`, `MCommand`), models, pairing (`PairingOffer`, `crewbase://pair?d=…`), `SessionKeys` (X25519 → HKDF per-direction keys and the relay token), `Sealer`/`Opener` (ChaCha20-Poly1305, 4-byte connection prefix + counter, replays dropped), `TextSocket` (relay) and `LANBrowser`/`LANClientSocket` (Bonjour `_crewbase._tcp`, TXT `room`). Tests run against a local relay with `CREWBASE_RELAY_URL`.
- `relay/`: a plain-JS Worker with a hibernating Durable Object per room. The first Mac to connect claims the room with a secret (only its hash is stored); devices connect with a token the relay stores as a hash; the pairing socket works only while a code is open and only once; frames for an offline phone wait up to 10 minutes (200 max); presence goes both ways so the phone knows when the Mac is offline. APNs JWTs are signed in the Worker with WebCrypto.
- Mac (`App/Mobile/`): `MobileBridge` (relay connection with backoff, pairing prompt, one session per device, a 1-second snapshot diff, message diffs from database observations, run events from `RunQueue`, commands through the same model functions as the UI), `MobileLANServer` (NWListener with WebSocket, same envelopes, the phone proves itself with its relay token), Settings › This Computer › Mobile. The identity (room, secret, X25519 key) lives in the Keychain; paired devices and their push preferences in settings.
- Phone (`Mobile/`, target `CrewbaseMobile`, bundle `app.crewbase.ios`, iOS 18): pair by QR or pasted link, LAN first when Prefer Same Wi‑Fi is on, then the relay; chats grouped by space with chips, channels, threads and coding chats, streaming replies with steps, Allow cards, photos, reactions, Needs You, notification preferences (sent to the Mac), an offline cache of the snapshot and the 30 latest chats, and the iPad split view with Return to send and ⌘N for a new chat.
- Push notifications: one team-scoped APNs key (Sandbox & Production) is set as `APNS_KEY_P8`, `APNS_KEY_ID` and `APNS_TEAM_ID` on both `crewbase-relay` (topic `app.crewbase.ios`) and `crewbase-relay-dev` (topic `app.crewbase.ios.dev`, its own App ID with Push Notifications). The phone reports its APNs environment from its embedded provisioning profile: the Simulator and Xcode installs use the sandbox, TestFlight and App Store builds (no embedded profile) use production. The relay picks the host from that, retries the other host once on `BadDeviceToken` and remembers the one that worked, drops tokens APNs rejects (410), and logs only the APNs status and reason (`wrangler tail`). The project's `aps-environment` is `development`; App Store export re-signs it as `production`. The Mac pushes only to devices that aren't connected, with generic text.
- Verified (2026-11-23, dev): Crewbase Dev paired with the dev iOS build in the Simulator; with the app closed, a Claude agent's reply produced `apns: 200 sandbox` on the dev relay and an "Assistant replied · Tap to read the reply." notification on the phone. Verified (2026-11-23, production): TestFlight build 6 on a real iPhone, paired with the stable Mac app through `crewbase-relay`, received the notification with the app closed.
- Audit fixes: a Remove made while the relay is unreachable is queued and sent on reconnect (before, the relay kept the device's token); channel messages carry their steps, errors and streaming state; the phone can change a channel's members and lead (Members in the channel's toolbar).
- Known gaps: channels have no photos or reactions (they have none on the Mac either); ⌘N for a new chat works only inside an agent's chat on iPad; thread list changes are fetched on open rather than pushed; the PRD's `newThread` is `send` with no thread. A channel lead answering a phone message, a removed device on cellular and the offline view are implemented but were not re-run end to end here.
- TestFlight: builds 2 to 6 are uploaded to App Store Connect (internal testing); build 6 is the first with the Phase 17 push changes.

### 7.21 Speech to Text for Agents (Phase 18)
Talk to agents instead of typing, on the Mac and the phone, with speech turned into text on the device.

- **Dictate in the composer:** a mic button in every composer (main chat, channels, the Agent Dock's quick chat, and the iPhone and iPad app). Click to start, click or press Return to stop. The words appear live in the composer so they can be edited before sending. Esc cancels.
- **Push to talk:** hold a shortcut (default ⌥ Space while Crewbase is in front; set in Settings › Keyboard Shortcuts) to dictate, and release to stop. **Send on Release** (off by default) sends as soon as the shortcut is released.
- **Voice from anywhere:** an optional global shortcut (starts Not Set) opens the dock's quick chat on the last agent and starts dictating.
- **Audio files for agents:** an audio or video file attached to a message (m4a, mp3, wav, mov, mp4) is transcribed and passed to the agent as text, with the file kept as an attachment. Agents also get a `transcribe_file` tool for audio files in their folders.
- **Private by default:** transcription runs on the device (on-device recognition only; nothing is sent to Apple or the AI provider until you send the text).
- **Settings › This Computer › Voice:** a Speech to Text switch (on by default) that turns off the mic buttons, push to talk, the voice shortcut, audio transcription and `transcribe_file`. When on:
  - **Engine:** Apple Speech (built in, words appear live) or a Whisper model run with WhisperKit on Core ML (Tiny, Base, Small, Large v3 Turbo), each with Download, Use and Delete. Whisper models download once from Hugging Face into the data folder's `Speech Models/`. The engine also transcribes audio attachments and `transcribe_file`. The phone uses Apple Speech.
  - **Language** (default: the system language), with the on-device model status, and **Translate to English** (Whisper only).
  - **Dictation:** Send on Release, Auto Stop after 2 to 10 seconds of silence, start and stop sounds, Remove Filler Words, and a Custom Vocabulary of names and terms to expect.
  - **Microphone:** the input device, default the system's.
  - **Permissions** for the microphone and speech recognition, with Open System Settings.
  - **Read Replies Aloud:** a Read Aloud item in a reply's ⋯ menu, an option to read the reply after a dictated message, a voice picker (Apple voices) and speed.
- **Permissions:** macOS and iOS ask for the microphone and speech recognition on first use. When either is denied, the mic button explains why and Settings › General › Speech shows the status with an **Open System Settings** button.
- **Status:** while listening, the composer shows a level meter and "Listening…"; the Dynamic Island and the phone show the same. A run never starts from speech alone without Send (unless Send on Release is on).

### 7.22 Releases and Downloads (Phase 19)
Versioned releases with tags, release notes and a downloadable Mac app.

- **Versions:** Semantic Versioning (`MAJOR.MINOR.PATCH`) in `project.yml`, shared by the Mac app and the iOS app's `CFBundleShortVersionString`; the build number goes up with every release.
- **Tags and GitHub Releases:** `scripts/publish-release.sh <version>` bumps the version, builds a notarized DMG with `scripts/release.sh`, tags `v<version>` on `main`, and creates a GitHub Release with `gh release create`. The DMG and its SHA-256 are attached, and release notes are generated from the Conventional Commit messages since the last tag (grouped as Features, Fixes, Other). The tag and release are created only after notarization succeeds.
- **Public download:** the repository is private, so GitHub release assets aren't publicly downloadable. Each release's DMG is also uploaded to a Cloudflare R2 bucket and served by the website: `crewbase.jbacule.com/download` always gives the latest DMG, and `crewbase.jbacule.com/download/<version>` a specific one. The website's Download page shows the latest version, its date, its size, the SHA-256 and the macOS requirement.
- **Notarization required:** public downloads are always notarized and stapled, so they open without warnings on any Mac. Releases built with `SKIP_NOTARIZE=1` are for this Mac only and are never published.
- **Update check in the app:** Settings › General › **Check for Updates** (and once a day in the background) reads a small `latest.json` from the website (version, date, notes URL, download URL). When a newer version exists, a banner offers **Download** (opens the download page) and **What's New** (opens the release notes). No auto-install in this phase.
- **TestFlight stays separate:** iOS builds keep going to TestFlight; the release script can also archive and upload the iOS build with the same version.

### 7.23 Website (Phase 20)
Crewbase's website at `crewbase.jbacule.com`, built with Astro and deployed to Cloudflare.

- **Stack:** an Astro static site in `site/` (replacing today's hand-written HTML), built to static files and deployed with Wrangler as a Worker with static assets on the `crewbase.jbacule.com` custom domain. No server code except the routing below. It uses the brand colors, logo and Title Case headings from `docs/DESIGN.md` and `docs/brand/`, works in light and dark, and fits a phone screen.
- **Pages:**
  - **Home** (`/`): what Crewbase is, the main features with screenshots, and a Download button.
  - **Download** (`/download/`): the latest version, the requirements and the release notes (7.22).
  - **Privacy Policy** (`/privacy/`): today's policy, kept up to date with every app permission (Gmail, Google Calendar, Google Chat, Slack, Jira, Notion, GitHub, the relay, speech).
  - **Terms of Service** (`/terms/`): new.
  - **Changelog** (`/changelog/`): built from the GitHub Releases.
- **Routing and redirects:** keep every URL that's already in use working. `/privacy` and `/privacy/` are both used by Google's OAuth Branding page. `/terms` and `/terms/` both work. `/download` and `/download/<version>` serve or redirect to the DMG in R2. `/latest.json` is the update feed. Unknown paths get a friendly 404, and `www`-style or old paths 301 to the right page.
- **Google Branding:** after the Terms page goes live, add `https://crewbase.jbacule.com/terms/` as the Terms of Service link on the Crewbase Google Auth Platform Branding page.
- **Deploy:** `npm run build` then `npx wrangler deploy` from `site/`; a GitHub Action can deploy on pushes to `main` that change `site/` (Cloudflare API token as a repository secret, set by the user).

### 7.24 Next Prompt Suggestion (Phase 21)
After an agent replies, the composer suggests one likely next prompt, like Claude Code does. You decide whether to use it.

- **One suggestion, shown as ghost text:** when a run finishes and the composer is empty, the suggested prompt shows in the composer as faint placeholder-style text (for example "Open a PR and merge it" or "Run the tests again"). It is never sent on its own.
- **Accept with Tab:** on the Mac (main chat, thread tabs, channels and the Agent Dock's quick chat) and on an iPad with a hardware keyboard, **Tab** puts the suggestion into the composer as real text, ready to edit or send with Return. Typing anything else, pasting, dictating or attaching a file dismisses it. Esc dismisses it too.
- **On the iPhone:** the same ghost text shows in the composer, with a small **Use** button beside it (and a swipe right on the composer) to accept it. Tapping into the composer and typing ignores it.
- **When it shows:** only after a run ends with a reply, for the chat that's open. Not while a run is working or queued, while an Allow card waits, after an error or a stopped run, or once the person has started typing. A new reply replaces the old suggestion; switching chats keeps each chat's suggestion until it's used or dismissed.
- **Where it comes from:**
  - First choice: if the provider's CLI reports its own next-prompt suggestion in the output Crewbase already reads (Claude Code's prompt suggestion), use it, at no extra cost.
  - Otherwise: after the reply finishes, Crewbase makes one short call to a fast model on the agent's own account (Claude Haiku for Claude agents, the small ChatGPT model for Codex agents; Gemini and OpenCode agents get none unless their CLI supplies one). It reads only the last request, the reply's text and, for coding agents, the chat's branch and whether there are uncommitted changes or an open PR. It returns one prompt of at most about 12 words, in the person's language, phrased as something the person would type. It runs after the reply is shown, so it never slows the reply.
  - Channels use the lead agent's account. A suggestion that fails or times out (5 seconds) is simply skipped.
- **Cost and privacy:** suggestion calls show on the Usage page as their own line ("Suggestions") under the agent's account. Nothing is sent anywhere the agent's own run didn't already go.
- **Settings:** a global **Suggest Next Prompt** switch in Settings › General (on by default), and a per-agent override in Agent Settings (Default, On, Off).
- **Phone:** the Mac sends the suggestion with the chat as a new optional field, so older phone builds just don't show it. The phone never makes its own AI calls. Accepting on the phone only fills the composer; sending works as today.

**As built in Phase 21 (deviations and details):**
- **Where suggestions come from:**
  - **Claude:** Claude Code 2.1.330 has its own suggestion. Crewbase runs chat turns with `--prompt-suggestions` and `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=1` (the flag alone does nothing in `-p` mode), and the CLI writes `{"type":"prompt_suggestion","suggestion":…}` about 1 s after `result`. The run ends at `result`: a background reader takes the rest of the output (up to 8 s), so the suggestion never holds the reply or the stop button up. The thread's next run stops a CLI that is still writing one, so two processes never share a session. The CLI gives none on a chat's first turn and sometimes skips one; then Crewbase makes the Haiku call.
  - **Codex:** `codex exec --json` 0.167 has no suggestion of its own, so every Codex reply gets one `gpt-6-luna` call: `codex exec --json --ephemeral --ignore-user-config --ignore-rules`, read-only, reasoning `none`, apps, browser and computer use off, and Crewbase's instructions as the model instructions file. It reads about 17k input tokens per call, mostly Codex's own base prompt.
  - **Fast-model call (Claude):** `claude --safe-mode -p … --output-format json --model claude-haiku-5-5 --system-prompt <instructions> --tools "" --setting-sources "" --strict-mcp-config --no-session-persistence`, on the agent's account (`RunEnvironment`, the same account resolution as its runs). Safe mode cuts startup from about 6 s to about 3 s.
  - **Gemini and OpenCode:** no suggestion.
- **Timeout:** 8 s rather than 5. Most of a call is the CLI starting: measured end to end, Claude took 3.3 to 6.1 s and Codex 4.5 to 5.8 s, so a 5 s limit dropped about a third of calls. Failures and timeouts are skipped silently.
- **Prompt:** the call sees the last user message (first 2,000 characters), the reply (last 4,000) and, for coding chats, `<repo>` with the branch, whether `git status --porcelain` shows changes, and the PR link. The instructions ask for exactly one message (an earlier "NONE when there's no obvious next step" made both Haiku and `gpt-6-luna` answer NONE to simple replies). Crewbase keeps the first line, strips quotes, labels and openers like "Thanks, that works.", drops NONE answers, and drops answers over 16 words or 140 characters.
- **Usage:** each fast-model call is a `run` row with source `suggestion` ("Suggestions" in the Source breakdown), on the agent, its account and the chat's thread. A call that never reached the model leaves no row. The CLI's own Claude suggestion adds no row (it is billed inside the run's CLI process). `lastRun(threadId:)` skips suggestion rows, so Auto New Chat still sees the real session.
- **Where it shows:** only `chat` runs (main chat, thread tabs, the dock's quick chat); tasks, routines, workflows, Side Questions and channel member runs get none. Channels get one call on the lead's account after all routed members finish with `done` (assigned coding handoffs are not waited for). The suggestion is saved on the reply (`MessageMeta.suggestion`, `ChannelMessageMeta.suggestion`) only when that reply is still the chat's latest, and kept in memory per composer (`AppModel.nextPrompts`, keys `t:<thread>` / `c:<channel>`) until a run starts there, it's used or dismissed. After a relaunch, Mac composers start without one; the phone still sees the saved field.
- **Mac composer:** the ghost text replaces the placeholder with a small Tab key cap. Tab goes to the @/$ suggestion list first, then to the next prompt (with neither, Tab does what it did before). Esc dismisses it before the dock's own Esc collapses the panel. Typing, pasting, an attachment or starting dictation dismisses it; Return with an empty composer sends nothing.
- **Settings:** stored as one JSON value under `nextPrompt` in the `setting` table (`NextPromptSettings`: `enabled`, plus per-agent `default`/`on`/`off`), so no migration. Settings › General › Composer › Suggest Next Prompt; the agent inspector's Rules card has a Suggest Next Prompt menu (Default (On/Off), On, Off). Turning it off hides what's showing and stops calls from the next run.
- **Phone:** `MMessage.suggestion: String?` (optional, additive; no protocol version bump) and `MNextPrompt.current(in:busy:dismissed:)`. It shows on the latest finished agent reply while the chat is idle, no Allow card waits and the composer is empty. The phone shows it as the text field's placeholder with a **Use** button inside the field; a swipe right on the field, or Tab on an iPad keyboard, uses it, and Esc dismisses it. Dismissals are kept per reply for the app session.
- **Debug harness:** `-debugP21Steps` (`App/DebugPhase21.swift`): `agent:`, `send:`, `channel:`, `waitSuggestion:`, `fake:`, `tab`, `esc`, `type:`, `clear`, `global:`, `mode:`, `dock:`, `log:`, `snap:`, `wait:`. The iOS Debug build takes `-debugPairLink <crewbase-dev://pair?d=…>` (pairs without the system's Open prompt) and `-debugOpenChat <agent name>` (opens that agent's main chat), so the Simulator check needs no taps.

### 7.25 Send Now for Queued Messages (Phase 22)
A message queued during a run can be sent right away, without waiting for the run to finish, like Claude Code's queue.

- **Send Now on each queued message:** every message in the queued list above the composer (main chat, thread tabs, channels, the Agent Dock's quick chat, and the iPhone and iPad app) gets a **Send Now** button next to its remove button. It sends only that message; any others stay queued in order.
- **Edit before sending:** clicking a queued message's text opens it for editing in place (Return saves, Esc cancels). Remove stays as today.
- **How it reaches the agent:**
  - First choice: deliver the message into the running session without stopping it, if the provider's CLI supports it in the mode Crewbase runs it (for example Claude Code's streaming input, read between steps). The agent keeps its progress and reads the message at its next step, like Claude Code's own queue.
  - Otherwise: stop the current run and resume the same session at once with the message, exactly like Steer (7.3.4), prefixed "(The person added this while you were working:)". The reply so far stays in the chat, and the session keeps its context.
  - Codex, Gemini and OpenCode use the stop-and-resume way unless their CLI supports live input.
- **Keyboard:** on the Mac, ⌘Return in the composer during a run sends that message now instead of queueing it (Return still queues, or steers if the agent is set to Steer). The helper line under the composer says so.
- **While an Allow card waits:** Send Now answers nothing on its own; the message is delivered when the run continues, or after the card is answered or the run stops.
- **Channels:** Send Now goes to the agent currently replying in the channel.
- **Phone:** the queued list and Send Now come to the phone through new optional frame fields and a new command, so older phone builds keep today's behavior.
- **Agent setting stays:** While Working (App Default, Queue, Steer) still sets what plain Return does; Send Now is the per-message override.
- **Pasting images on the Mac:** ⌘V or Edit › Paste in a composer that takes files (main chat, thread tabs, the dock's quick chat) attaches what the clipboard holds, exactly like a dropped or picked file: a screenshot (⌃⇧⌘4), an image copied from Preview or a browser, PNG or TIFF data, several images copied at once (each becomes its own attachment), and files copied in Finder. Each pasted image puts an **[Image #N]** mention at the caret, as Claude Code's CLI does, so the text can say which image it means; the agent is told which file each mention is. Images show as numbered thumbnails above the text (no file name chips), each with ✕ at its top right (which also removes its mention and renumbers the rest) and a click to see it large. Plain text still pastes as text, also when a document puts a picture of the selection on the clipboard beside the text. Channels take no files, so ⌘V there pastes text only.

**As built (Phase 22):**
- **Claude delivers live.** Claude runs now always use `--input-format stream-json --replay-user-messages`: the prompt is the first stdin line and stdin stays open while the run works. Send Now writes the message as another stdin line with its own `uuid`; Claude Code (checked on 2.1.330) reads it at its next step (after the current tool call returns) and echoes it back with that `uuid`, which is when Crewbase shows it. In a chat the reply so far is closed (status Done, its steps kept), the person's message is stored after it and a new reply continues the same run (one run row, one session). A message that arrives as a turn ends starts a second turn in the same process; stdin closes only after a turn ends with nothing waiting, so the CLI exits. Usage adds the turns' tokens; `total_cost_usd` is already a running total. In channel, task and other threads the reply isn't split: the message is stored in the thread and the one reply covers both. A message the CLI never read (the run was stopped first, or a backup model took over) goes back to the front of the queue, and one still unread 15 seconds after a turn ended closes stdin so the run can end. If Claude's reply is already finishing (stdin closed), Send Now doesn't stop it: the message goes next.
- **Codex, Gemini and OpenCode stop and resume.** `codex exec` (0.167) has no input while it runs: `codex queue --thread` stores a message for the session, but a running `exec` never reads it (checked live). So Send Now on them stops the run and resumes the same session with the Steer line, as Steer does; the reply so far stays (`_Stopped._` when it had no text yet).
- **Allow cards:** Claude, the only provider with cards, reads the message only once the waiting tool call returns, so Send Now never answers a card; the other providers have no cards.
- **Queue items** keep their files (before, a queued message dropped its attachments), `$skill` notes and reply quote. A message being delivered shows **Sending** (spinner) until the agent reads it and can't be edited or removed meanwhile. Edit: click the text; Return or clicking away saves, Esc cancels; an emptied message is removed.
- **⌘Return** while a reply runs sends the message now (in Steer mode too); idle, the dock's ⌘Return still starts a background task. Helper lines: "Return queues your message until this reply is done · ⌘Return sends it now." (Queue), "Return stops this reply and sends your message · ⌘Return sends it without stopping." (Steer, Claude), "Return queues your message until the channel is done · ⌘Return sends it now." (channels).
- **Channels queue now** (before, Return did nothing while a channel answered, and the phone got "still answering"). Queued channel messages go one at a time once the channel is idle. Send Now posts the person's message to the channel at once and hands it to every member replying now (live for Claude members); members that can't take it live are stopped and resumed with it (`ChannelService.send(routeTo:steer:existing:)`). With nobody replying yet (the lead still deciding) it moves to the front of the queue.
- **Phone:** `MSnapshot.queued` (optional `[MQueued]`: id, chat, text, sending, file count) and the commands `sendQueuedNow`, `removeQueued`, `editQueued`. The phone shows the queued list above its composer with Send Now, ✕ and tap-to-edit (an alert). A Mac before Phase 22 sends no `queued`, so the phone shows nothing new; an older phone ignores the field and queues as before; an older Mac drops the new commands (it never offers them). A `send` to a busy channel from any phone now queues instead of failing.
- **What broke paste:** the composer is a plain-text `NSTextView` (`importsGraphics` off). With only image data on the clipboard (a screenshot, Preview's Copy) it disables Paste (so ⌘V does nothing) because it can't read image types, and Crewbase's `paste(_:)` override never ran. A browser's Copy Image (PNG plus the image's address as text) took the text path and pasted the URL. Fixed by validating Paste for images and files in composers that take files, and by `PasteDecision`: files → attach, image data with no text or only a link → image, anything else → text. Each pasteboard item becomes its own PNG in `uploads/` (`pasted-<time>.png`, `-2`, `-3`… within a second). Finder copies already worked.
- **Auto Mode and fewer Allow cards (PR 71, part of Phase 22):** Developer Claude agents get an **Auto Mode** switch (Permissions, `agent.autoMode`, migration `v15-auto-mode`) that runs Claude Code with `--permission-mode auto`, and the Developer rules ask less in both modes: shell structure (loops, subshells, `done < file`), wrappers checked by what they run (`timeout`, `env`, `command`), `cd` followed between parts, variables set in the same command, the scratchpad counted as inside the project, read-only `gh api`, `python -c`. Replaying 67 real prompts, 37 now run without asking. **Auto Mode keeps Crewbase's rules through a `PreToolUse` hook:** checked live on Claude Code 2.1.330, auto mode alone ran `git push`, `rm` and `echo … > .env` without asking, so every Bash, Write and Edit call first runs `Crewbase --permission-hook` (`PermissionHook`), which applies the same `ApprovalPolicy` as the Allow tool with the run's folders and Always Allow rules: `.env` writes are denied, what Crewbase always asks about (push, PR commands, `rm`, `docker`, `aws`, `curl`, commands outside the project…) is asked and reaches the Allow card, everything else is left to Claude Code's check. The hook answers in 10 to 20 ms once warm. Shell writes to `.env` (`>`, `tee`, `cp`) are now refused in the normal Developer mode too (before, only the Write and Edit tools were). Live: a loop, `timeout`/`env` wrappers, a `gh api` read and a scratch write ran without cards in both modes, and `git push` raised a card in both (Auto Mode 21.7 s, off 16.0 s for that task).
- **Where the time goes (measured):** Crewbase starts a run 4 to 8 ms after the message; its MCP tool server adds nothing measurable to the CLI's start (1.5 to 2.0 s for "say hi" with or without it); the same coding task took 11.9 s in Crewbase Dev and 13.9 s in plain `claude -p`. In real use (last 3 days) the long runs are the agents' own work (a 145-minute run had 119 steps, 60 of them Bash) on Full Access agents that never show cards; one 73-minute run mostly waited for another agent's Crewbase Dev, since only one can run at a time. Messages sent during those runs now have Send Now instead of waiting.
- **Reply footer:** the hover actions (React, Reply, More) sit after "N steps · time · model", so the hidden bar no longer leaves a gap before it.
- **Debug harness:** `-debugP22Steps` (`App/DebugPhase22.swift`): `agent:`, `newChat`, `clip:png|tiff|browser|multi|files|text`, `paste` (validates Edit › Paste, then sends `paste:` as ⌘V does), `type:`, `submit`, `send:`, `queue:`, `now:`, `sendNow:<i>`, `edit:<i>|<text>`, `waitStep`, `waitIdle`, `channel:`, `channelSend:`, `channelSendNow:<i>`, `channelWaitIdle`, `log`, `snap:`, `wait:`.
- **Verified live in Crewbase Dev:** a Claude run writing five files read a Send Now message after its third file, answered it and wrote the last two in the same run, while the other queued message stayed queued and, edited, was sent afterwards; the same from the iPhone Simulator (eight files, Send Now tapped on the phone); a Codex run stopped and resumed with the message and finished its commands; a channel lead got it live; pasted PNG, TIFF, browser-style and multi-image clipboards attached, and Claude read three pasted images (and which one `[Image #3]` meant). Not run live: the dock's quick chat (it uses the same composer and model code), Gemini/OpenCode, an older phone build (covered by the protocol tests).

### 7.26 Parallel Crewbase Dev Builds

Only one Crewbase Dev could run at a time (one bundle ID, data folder, Keychain service and relay room), so agents in different worktrees waited for one another: one run sat about 73 minutes waiting for another agent's Crewbase Dev (7.25). A Debug build made in `.claude/worktrees/<name>/` is now its own instance: bundle `app.crewbase.mac.dev.<name>`, menu bar name "Crewbase Dev (<name>)", data and agent folders under `Crewbase Dev Instances/<name>/`, Keychain service `app.crewbase.mac.dev.<name>` (its own relay room) and namespaced notifications. `CREWBASE_INSTANCE=<name>` names one anywhere; the main checkout's Dev and stable are unchanged; `scripts/dev-seed.sh --instance <name>` seeds one. Details in `docs/ENVIRONMENTS.md`.
- Verified (2026-11-24): two named Dev builds ran side by side next to stable, each with its own database (checked with `lsof`), workspace folder, relay room and tool server database.

## 8. Non-Functional Requirements
- **Performance:** cold launch under 1 second to an interactive window on Apple silicon; streaming text renders without dropped frames; idle CPU near 0%.
- **Reliability:** a crashed or killed CLI marks its run as error without affecting others; the database uses WAL mode.
- **Security and privacy:** no telemetry; secrets in Keychain only; the database is owner-only; the webhook listener binds to 127.0.0.1; "Full Access" agents are clearly labeled.
- **Accessibility:** all controls have labels; full keyboard navigation; respects Reduce Motion and Increase Contrast; Dynamic Type where SwiftUI supports it on macOS.
- **Localization-ready:** user-facing strings go through String Catalogs (English only in v1).

## 9. Keyboard Shortcuts
⌘N / ⌘T new thread tab, ⌘W close tab, ⌃Tab / ⌃⇧Tab next and previous tab, ⇧⌘N new agent, ⌘1–⌘8 switch areas, ⌘F search, ⌘. stop run, ⌘, settings, ⌥⌘Space toggle dock, Return send, ⇧Return new line, Esc close sheet or collapse dock.

## 10. Phases and Acceptance Criteria

Each phase ends with: every new or changed screen uses the shared components from `App/DesignSystem/` (no default control chrome), `xcodegen generate` succeeds, `xcodebuild -scheme Crewbase -destination 'platform=macOS' build` succeeds with no warnings treated as errors, `swift test` in `Packages/CrewbaseCore` passes, the app launches and the phase's acceptance checks pass, and the work is committed on a `phase-N-<name>` branch, pushed, and opened as a pull request against `main`.

| # | Phase | Scope | Acceptance |
|---|---|---|---|
| 1 | Foundation | XcodeGen project, CrewbaseCore package, GRDB schema and migrations, seed agent, provider detection, Claude and Codex runners and parsers, RunQueue, main window with sidebar rail, Agents list, streaming chat with steps, stop, thread picker, search | Chat with the seeded Claude agent streams live; switching it to ChatGPT works and resumes; stop works; parser unit tests pass on recorded fixtures |
| 2 | Providers and Accounts | Detection UI, sign-in status, Add Account via browser for Claude and Codex, per-agent account, pooling, API keys in Keychain, Use My Claude Code Setup, model visibility, Test Connection, Gemini and OpenCode text mode, sidebar usage rings (7.14) | A second Claude account can be added through the browser and an agent runs on it; Test Connection succeeds for installed providers; after a Claude run, that account's ring and popover show the 5-hour and weekly usage |
| 3 | Agent Depth and Client Spaces | Agent settings inspector, instructions, MCP tool server with memory tools (including `save_space_memory`), memories UI, skills (catalog data, assignment, workspace delivery), attachments, Library; client spaces (7.13): migration, space settings (brief, shared memories, default accounts, folder, archive), agents list switcher and grouped sections, move between spaces with folder move, Space filter in Library | An agent in a space receives the client brief and shared memories (unit test on the assembled system prompt); moving an agent to another space moves its folder; telling an agent to remember a fact creates a memory via the tool; an assigned skill appears in `.claude/skills`; attached and created files show in Library with Quick Look |
| 4 | Dock and Background | Screen-edge dock with quick chat, MenuBarExtra, keep running with window closed, launch at login, global hotkey | Dock shows pinned agents; quick chat sends and streams; app keeps running after closing the window |
| 5 | Tasks and Schedule | Tasks screen and statuses, badges, notifications, routines editor, scheduler, month calendar with notes, Space filters | A task finishes and shows in Needs You with a notification; a routine's Test Run leaves a note on today's date |
| 6 | Usage | Usage queries and screen with Swift Charts and breakdowns, Space filter and Space breakdown | Totals match the sum of `run` rows; breakdown tabs switch; filtering by a space counts only runs recorded in that space |
| 7 | Marketplace | Apps (5: Gmail, Slack, Jira, Notion, GitHub) with Keychain and tool server tools, Gmail OAuth, per-space and Global connections with fallback (7.13), agent catalog, skill catalog, create and import skills | Connecting GitHub with a token lists repos through an agent; connecting Jira lets an agent run a JQL search; a Jira connected to space A is not available to agents in space B; adding a catalog agent creates it with skills; importing a skill from a GitHub link works |
| 8 | Workflows | Canvas editor, node inspector, engine, runs panel, approvals, schedule trigger, webhook listener | Trigger → Prompt → LLM → Condition → Approval → Output runs, pauses for approval, and completes after Approve |
| 9 | Polish and Ship | App icon, accessibility pass, empty states, keyboard shortcuts, Developer ID signing, notarization script, DMG script, README | `scripts/release.sh` produces a notarized DMG when signing credentials are present (credentials are never committed) |
| 10 | Channels and Thread Tabs | Chat list filter and sort, row menu, "+" menu, Open in New Window, thread tabs, thread tools in the tool server, channels with lead routing, mentions, Reply and parallel replies, Channel Settings (7.3.1 to 7.3.3) | Filter and sort change the list and persist; tabs open, close and persist; an agent answers "what did we talk about in my other thread?" with `search_threads` / `read_thread`; in a channel with a Claude and a ChatGPT agent, "@Name" and a Reply go to that agent, an unmentioned question is answered by the lead, a message meant for another member is assigned to it, and "@Everyone" goes to both, each replying as itself; deleting a member keeps the channel history |
| 11 | Agent Settings | Regrouped agent inspector (7.3.4): Backup Models with ask-or-switch, Chat Color, Folders with add-dir and exclusions, Advanced (Queue or Steer, New Chat, Delete History, Agent Starts New Chats, Show the Plan), Notify Me, Usage and Apps rows; Settings › General › Notifications; Phase 10 polish (7.3.5) | A forced usage-limit error offers backups (ask on) or switches to the next backup (ask off) and returns later; Steer stops and resumes with the new message; an added folder is readable by Claude and Codex runs; an excluded folder is refused by Claude; Notify Me levels change which notifications post |
| 12 | Rich Messages and Attachments | Everything in 7.3.6 | A reply with a table, code, LaTeX, a mermaid flowchart and pie, an image and a link renders each richly; ⌘V of an image sends it and the agent describes it; `attach_file` shows a preview card and opens the preview pane; React, Pin, Branch from Here and Send to Channel work |
| 13 | This Computer | Settings › This Computer: App Behavior, Dynamic Island, Agent Dock, Computer Use (7.16) | Hold ⌘Q quits only on hold or double press while a run is active; the Mac stays awake on power with a routine due; the island shows a working agent and expands on hover; Above Other Apps and In the Crewbase Window dock positions work, with the strip wash when an agent asks; Computer Use permissions show the right status, and a Claude agent with Computer Use on takes a screenshot and clicks after the inline Allow |
| 14 | Agent Dock Check and Fixes | Audit of the dock end to end and every fix in 7.17; plain-text previews and Mermaid pie labels (Phase 12) | Quick chat sends, streams, queues, steers and runs ⌘Return tasks on Claude and Codex; the limit card switches models in the dock; a channel opens and replies in the quick chat; no layouts or follow-pointer ticks while idle and the wash costs under 1% CPU; chat list rows show no Markdown; tiny pie slices don't overlap |
| 15 | Coding Agents | Everything in 7.18: Project and Developer access, Allow cards, coding chats with worktrees, dev servers and previews, the changes card, the Builder template, and coding handoffs in channels | A coding agent fixes a bug in a worktree, runs the tests, checks the page with a preview, commits, and pushes and opens a PR after Allow; Deny stops it and it asks; in a channel the lead hands the work over, reviews the report and asks for a change, and the member fixes it |
| 16 | Keyboard Shortcuts | Everything in 7.19 | Each global shortcut fires from another app with Crewbase hidden; a duplicate is refused and the old key kept; system, in-app and ⌘-letter keys warn; clearing works; the dock toggles open and closed on repeated presses |
| 17 | Crewbase Mobile | Everything in 7.20: the Cloudflare relay with end-to-end encryption, QR pairing and device removal, Bonjour on the same network, MobileBridge on the Mac, the iPhone and iPad app (spaces, agents, channels, threads, chat, Needs You, coding chats), pushes, a TestFlight build | A paired iPhone on cellular data lists the Mac's spaces and agents, sends a message and watches the reply stream; a channel message is answered by its lead; an Allow card is answered from the phone; a removed device can't reconnect; the relay only ever sees ciphertext; with the Mac asleep the phone shows the last chats read-only; the build installs from TestFlight on iPhone and iPad |
| 18 | Speech to Text | Everything in 7.21: composer mic and push to talk on the Mac, dock and phone, the optional global voice shortcut, audio attachments and `transcribe_file`, on-device Apple Speech with language setting and permissions | Dictating "summarize the last three emails" into an agent's composer shows the words live and sends after Return; push to talk with Send on Release sends on release; an attached m4a reaches the agent as text; with Wi-Fi off, dictation still works; denied microphone access shows the System Settings link |
| 19 | Releases and Downloads | Everything in 7.22: Semantic Versioning, `scripts/publish-release.sh` with tags, GitHub Releases and generated notes, notarized DMG uploaded to R2, `latest.json`, Check for Updates in the app | Publishing 0.2.0 creates tag `v0.2.0`, a GitHub Release with the DMG, its SHA-256 and notes grouped from the commits, and `crewbase.jbacule.com/download` serves that notarized DMG, which opens without a warning on another Mac; an installed 0.1.0 shows the update banner |
| 20 | Website | Everything in 7.23: the Astro site with Home, Download, Privacy, Terms and Changelog, routing and redirects, deploy to Cloudflare on `crewbase.jbacule.com`, Terms link on Google Branding | Every page loads on desktop and phone in light and dark; `/privacy`, `/privacy/`, `/terms` and `/terms/` all work; `/download` gives the latest DMG; an unknown path shows the 404 page; the Google consent screen shows the Terms link |
| 21 | Next Prompt Suggestion | Everything in 7.24: one ghost-text suggestion after each reply on the Mac (chats, threads, channels, the dock), iPad and iPhone; Tab or Use to accept; the CLI's own suggestion when available, otherwise one fast-model call on the agent's account; global and per-agent settings; usage tracking; the optional mobile field | After a Claude coding agent replies, its composer shows one gray suggestion; Tab fills the composer and Return sends it; typing dismisses it; nothing shows while a run works or an Allow card waits; a Codex agent gets one too; the paired iPhone shows the same suggestion and Use fills its composer; with the setting off, no suggestion calls appear on the Usage page |
| 22 | Send Now for Queued Messages | Everything in 7.25: Send Now and edit on queued messages on the Mac (chats, threads, channels, the dock) and the phone, live delivery into a running Claude session where the CLI allows it, otherwise stop and resume like Steer, ⌘Return to send now, the optional mobile fields and command; pasting images from the clipboard into the Mac composer (screenshots, Preview, browsers, PNG/TIFF, several at once, Finder files) as attachments with [Image #N] mentions, numbered thumbnails with remove and click to enlarge; Auto Mode for Developer Claude agents with the PreToolUse permission hook and the wider Developer rules (PR 71) | During a long Claude coding run, a queued message's Send Now reaches the agent and it answers it without losing its work; with two queued, Send Now on the second leaves the first queued; editing a queued message changes what is sent; a Codex agent's Send Now stops and resumes with the message; the iPhone shows the queued list and Send Now works there; an older phone build still queues as before; a pasted screenshot attaches as a removable thumbnail and the agent can see it; plain text still pastes as text; in Auto Mode a normal coding task raises no Allow cards while git push, rm and .env writes still ask or are refused |

## 11. Engineering Conventions
- Swift 6 language mode with strict concurrency; no force-unwraps outside tests.
- Conventional Commits (`feat(chat): …`, `fix(runner): …`). No AI attribution or co-author lines in commits or pull requests.
- Never commit secrets, tokens, `.env` files or signing credentials.
- Keep UI strings in Title Case for labels and sentence case for sentences (section 4).
- Unit tests live in `Packages/CrewbaseCore/Tests`; recorded CLI output fixtures live in `Tests/CrewbaseCoreTests/Fixtures/`.
- Do not run real sign-in flows or send messages to external services in automated tests.
- Live test runs use only Claude (prefer `claude-haiku-5-5`) and ChatGPT/Codex (prefer `gpt-6-luna`), the providers the owner subscribes to. Never run Gemini or OpenCode live (no runs, no Test Connection); cover them with unit tests on synthetic output.

## 12. Risks and Open Questions
| Risk | Mitigation |
|---|---|
| CLI flags or output formats change between versions | Parsers ignore unknown events; fixtures per CLI version; show the CLI version in Providers |
| `claude auth login` behavior (browser vs pasted code) differs by version | Support both paths; verify on the installed version in Phase 2 |
| Codex sign-in stores credentials in a shared location despite `CODEX_HOME` | Verify in Phase 2; if so, limit Codex to one account and say so in the UI |
| Non-activating panel keyboard focus is fiddly | Build the dock as an `NSPanel` subclass with `canBecomeKey = true` and test focus early in Phase 4 |
| Notarization needs a paid Developer ID | Release script skips signing when credentials are absent and still builds an unsigned DMG |

## 13. Design Reference
The design artifact for this PRD shows the main window (agents and chat), the screen-edge dock, Tasks, Schedule, Workflows, Usage, Marketplace and Settings › Providers. Link: see `docs/DESIGN.md`.
