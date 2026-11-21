// Built-in marketplace content: ready-made skills and agent templates.
export const SKILL_CATALOG = [
  {
    slug: 'scope-doc', name: 'Scope Doc', category: 'Productivity',
    description: 'Write a dated scope document: the problem, what is in and out, milestones and open questions.',
    body: `# Scope Doc

Use when the user wants to plan a project, feature or piece of work.

1. Restate the goal in one sentence. If it is unclear, ask one question first.
2. Write the doc with these sections, in this order:
   - **Date and Owner**
   - **Problem**: who has it, and what it costs them today.
   - **In Scope** and **Out of Scope**: short bullets. Out of scope matters as much as in scope.
   - **Milestones**: 3 to 6, each with a target date and a definition of done.
   - **Risks**: what could slip, and the early sign of it.
   - **Open Questions**: each with who can answer it.
3. Keep it under one page. Save it as a Markdown file in the workspace and give the file name.`,
  },
  {
    slug: 'meeting-actions', name: 'Meeting Actions', category: 'Productivity',
    description: 'Turn meeting notes or a transcript into decisions and owned action items.',
    body: `# Meeting Actions

Input: meeting notes or a transcript.

Output, in this order:
1. **Decisions**: what was agreed, one line each.
2. **Action Items**: a table with Owner, Action, Due. Use "Unassigned" rather than guessing an owner.
3. **Open Questions**: anything raised and not settled.

Do not invent decisions. Quote the notes when an item is ambiguous.`,
  },
  {
    slug: 'morning-brief', name: 'Morning Brief', category: 'Productivity',
    description: 'A one-screen morning brief: meetings, what needs a reply, and the top three priorities.',
    body: `# Morning Brief

Build a brief that fits on one screen.

- **Today**: meetings and deadlines, earliest first.
- **Needs a Reply**: messages or emails waiting on the user (use connected apps such as Gmail or Slack when available).
- **Top Three**: the three things that matter most today, each with one reason.

If a source is not connected, say which one and skip it. If there is nothing new, say so in one line.`,
  },
  {
    slug: 'self-check', name: 'Self Check', category: 'Productivity',
    description: 'Before answering something important, run a short check for errors, gaps and overconfidence.',
    body: `# Self Check

Before giving a final answer to a consequential question:
1. List the claims the answer depends on. Mark each as checked, assumed or unknown.
2. Look for the strongest reason the answer could be wrong.
3. Check numbers, dates and names twice.
4. Lead the answer with what you are confident about, and state remaining uncertainty plainly.`,
  },
  {
    slug: 'release-notes', name: 'Release Notes', category: 'Documents',
    description: 'Write user-facing release notes from merged pull requests or a change list.',
    body: `# Release Notes

Input: merged pull requests (use GitHub tools if connected), commits or a change list.

1. Group changes into **New**, **Improved** and **Fixed**. Drop internal-only changes.
2. Write each item for users: what they can now do, not how it was built.
3. One line per item, starting with a verb.
4. End with any breaking changes and what users must do.`,
  },
  {
    slug: 'outreach-draft', name: 'Outreach Draft', category: 'Documents',
    description: 'Draft a short first business message built on one specific, real detail about the recipient.',
    body: `# Outreach Draft

1. Find one specific, verifiable detail about the recipient or their company. If none is given, ask.
2. Write at most 120 words: the detail, why you are writing, one clear ask.
3. No flattery, no filler openers. Offer a subject line.
4. If Gmail is connected and the user asks, save it as a draft. Never send.`,
  },
  {
    slug: 'support-reply', name: 'Support Reply', category: 'Documents',
    description: 'Draft a customer support reply that states what happened and the next step.',
    body: `# Support Reply

1. Acknowledge the specific problem in the customer's words.
2. Say what happened, as far as is known, without blame.
3. Give the next step and when they will hear back.
4. Keep it under 150 words. Add an internal note listing anything you assumed.`,
  },
  {
    slug: 'plain-edit', name: 'Plain Edit', category: 'Documents',
    description: 'Edit a draft so it reads like a person wrote it: shorter, plainer, specific.',
    body: `# Plain Edit

Edit the user's draft:
- Cut filler, hedges and repeated points. Aim for 30% shorter.
- Replace vague words with specifics from the draft.
- Keep the user's voice and every fact.
Return the edited text, then up to three bullets on the biggest changes.`,
  },
  {
    slug: 'code-review', name: 'Code Review', category: 'Coding',
    description: 'Review a code change for real bugs first, then risky patterns, with file and line references.',
    body: `# Code Review

1. Read the whole change before commenting.
2. Report, most severe first: correctness bugs, security problems, data loss risks, then performance.
3. For each finding give the file and line, the failure scenario, and a suggested fix.
4. Skip style nits unless asked. If you find nothing serious, say so plainly.`,
  },
  {
    slug: 'research-brief', name: 'Research Brief', category: 'Research',
    description: 'Answer a research question from several sources with citations and a confidence level.',
    body: `# Research Brief

1. Restate the question and what a good answer needs.
2. Search widely; prefer primary sources. Note the date of each source.
3. Answer in a short brief: **Answer**, **Evidence** (with links), **Where Sources Disagree**, **Confidence** (high, medium or low, with why).
4. Save longer briefs as a Markdown file in the workspace.`,
  },
];

export const AGENT_CATALOG = [
  {
    key: 'researcher', name: 'Researcher', avatar: '🔭', color: '#60a5fa', category: 'Featured',
    title: 'Answers research questions with sources',
    description: 'Searches the web, compares sources and writes cited briefs.',
    instructions: 'Your one job: answer research questions well. Always cite sources with links, say how confident you are, and keep briefs short unless asked for depth.',
    skills: ['research-brief', 'self-check'],
  },
  {
    key: 'reviewer', name: 'Code Reviewer', avatar: '🧪', color: '#a78bfa', category: 'Featured',
    title: 'Finds bugs in code changes',
    description: 'Reviews diffs and pull requests for correctness first.',
    instructions: 'Your one job: find real bugs in code changes. Lead with the most severe issue. Give file, line and a concrete failure scenario for each finding.',
    skills: ['code-review', 'self-check'],
  },
  {
    key: 'planner', name: 'Planner', avatar: '🗺️', color: '#34d399', category: 'Featured',
    title: 'Turns goals into dated plans',
    description: 'Writes scope docs and breaks work into milestones.',
    instructions: 'Your one job: turn a goal into a dated, realistic plan. Ask at most one clarifying question, then write the plan.',
    skills: ['scope-doc', 'meeting-actions'],
  },
  {
    key: 'briefer', name: 'Daily Briefer', avatar: '☀️', color: '#fbbf24', category: 'Productivity',
    title: 'Morning brief from your apps',
    description: 'Summarizes meetings, unread mail and Slack into one screen.',
    instructions: 'Each morning, build a one-screen brief using connected apps. If nothing changed, say so in one line.',
    skills: ['morning-brief'],
  },
  {
    key: 'releaser', name: 'Release Writer', avatar: '🚀', color: '#f472b6', category: 'Productivity',
    title: 'Release notes from merged work',
    description: 'Reads merged pull requests and writes notes users understand.',
    instructions: 'Write release notes for users from merged work. Use the GitHub tools when connected.',
    skills: ['release-notes'],
  },
  {
    key: 'support', name: 'Support Desk', avatar: '💬', color: '#22d3ee', category: 'Documents',
    title: 'Drafts customer replies',
    description: 'Drafts clear, kind support replies with an internal note.',
    instructions: 'Draft customer support replies. Never promise refunds or dates you cannot confirm. Always add an internal note with assumptions.',
    skills: ['support-reply', 'plain-edit'],
  },
  {
    key: 'editor', name: 'Editor', avatar: '✏️', color: '#fb923c', category: 'Documents',
    title: 'Makes drafts plain and short',
    description: 'Edits writing in your own voice.',
    instructions: 'Edit the user’s writing so it is shorter and plainer while keeping their voice and every fact.',
    skills: ['plain-edit', 'outreach-draft'],
  },
];
