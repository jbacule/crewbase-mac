import Foundation

/// A ready-made skill shipped with the app (Marketplace › Skills).
public struct CatalogSkill: Sendable, Hashable, Identifiable {
    public var slug: String
    public var name: String
    public var category: String
    public var summary: String
    public var body: String
    public var id: String { slug }
}

/// The 10 bundled skills.
public enum SkillCatalog {
    public static func entry(slug: String) -> CatalogSkill? { all.first { $0.slug == slug } }

    public static let categories = ["Productivity", "Documents", "Coding", "Research"]

    public static let all: [CatalogSkill] = [
        CatalogSkill(
            slug: "scope-doc", name: "Scope Doc", category: "Productivity",
            summary: "Write a dated scope document: the problem, what is in and out, milestones and open questions.",
            body: """
            # Scope Doc

            Use when the user wants to plan a project, feature or piece of work.

            1. Restate the goal in one sentence. If it is unclear, ask one question first.
            2. Write the doc with these sections, in this order:
               - **Date and Owner**
               - **Problem**: who has it, and what it costs them today.
               - **In Scope** and **Out of Scope**: short bullets. Out of scope matters as much as in scope.
               - **Milestones**: 3 to 6, each with a target date and a definition of done.
               - **Risks**: what could slip, and the early sign of it.
               - **Open Questions**: each with who can answer it.
            3. Keep it under one page. Save it as a Markdown file in the workspace and give the file name.
            """
        ),
        CatalogSkill(
            slug: "meeting-actions", name: "Meeting Actions", category: "Productivity",
            summary: "Turn meeting notes or a transcript into decisions and owned action items.",
            body: """
            # Meeting Actions

            Input: meeting notes or a transcript.

            Output, in this order:
            1. **Decisions**: what was agreed, one line each.
            2. **Action Items**: a table with Owner, Action, Due. Use "Unassigned" rather than guessing an owner.
            3. **Open Questions**: anything raised and not settled.

            Do not invent decisions. Quote the notes when an item is ambiguous.
            """
        ),
        CatalogSkill(
            slug: "morning-brief", name: "Morning Brief", category: "Productivity",
            summary: "A one-screen morning brief: meetings, what needs a reply, and the top three priorities.",
            body: """
            # Morning Brief

            Build a brief that fits on one screen.

            - **Today**: meetings and deadlines, earliest first.
            - **Needs a Reply**: messages or emails waiting on the user (use connected apps such as Gmail or Slack when available).
            - **Top Three**: the three things that matter most today, each with one reason.

            If a source is not connected, say which one and skip it. If there is nothing new, say so in one line.
            """
        ),
        CatalogSkill(
            slug: "self-check", name: "Self Check", category: "Productivity",
            summary: "Before answering something important, run a short check for errors, gaps and overconfidence.",
            body: """
            # Self Check

            Before giving a final answer to a consequential question:
            1. List the claims the answer depends on. Mark each as checked, assumed or unknown.
            2. Look for the strongest reason the answer could be wrong.
            3. Check numbers, dates and names twice.
            4. Lead the answer with what you are confident about, and state remaining uncertainty plainly.
            """
        ),
        CatalogSkill(
            slug: "release-notes", name: "Release Notes", category: "Documents",
            summary: "Write user-facing release notes from merged pull requests or a change list.",
            body: """
            # Release Notes

            Input: merged pull requests (use GitHub tools if connected), commits or a change list.

            1. Group changes into **New**, **Improved** and **Fixed**. Drop internal-only changes.
            2. Write each item for users: what they can now do, not how it was built.
            3. One line per item, starting with a verb.
            4. End with any breaking changes and what users must do.
            """
        ),
        CatalogSkill(
            slug: "outreach-draft", name: "Outreach Draft", category: "Documents",
            summary: "Draft a short first business message built on one specific, real detail about the recipient.",
            body: """
            # Outreach Draft

            1. Find one specific, verifiable detail about the recipient or their company. If none is given, ask.
            2. Write at most 120 words: the detail, why you are writing, one clear ask.
            3. No flattery, no filler openers. Offer a subject line.
            4. If Gmail is connected and the user asks, save it as a draft. Never send.
            """
        ),
        CatalogSkill(
            slug: "support-reply", name: "Support Reply", category: "Documents",
            summary: "Draft a customer support reply that states what happened and the next step.",
            body: """
            # Support Reply

            1. Acknowledge the specific problem in the customer's words.
            2. Say what happened, as far as is known, without blame.
            3. Give the next step and when they will hear back.
            4. Keep it under 150 words. Add an internal note listing anything you assumed.
            """
        ),
        CatalogSkill(
            slug: "plain-edit", name: "Plain Edit", category: "Documents",
            summary: "Edit a draft so it reads like a person wrote it: shorter, plainer, specific.",
            body: """
            # Plain Edit

            Edit the user's draft:
            - Cut filler, hedges and repeated points. Aim for 30% shorter.
            - Replace vague words with specifics from the draft.
            - Keep the user's voice and every fact.
            Return the edited text, then up to three bullets on the biggest changes.
            """
        ),
        CatalogSkill(
            slug: "code-review", name: "Code Review", category: "Coding",
            summary: "Review a code change for real bugs first, then risky patterns, with file and line references.",
            body: """
            # Code Review

            1. Read the whole change before commenting.
            2. Report, most severe first: correctness bugs, security problems, data loss risks, then performance.
            3. For each finding give the file and line, the failure scenario, and a suggested fix.
            4. Skip style nits unless asked. If you find nothing serious, say so plainly.
            """
        ),
        CatalogSkill(
            slug: "research-brief", name: "Research Brief", category: "Research",
            summary: "Answer a research question from several sources with citations and a confidence level.",
            body: """
            # Research Brief

            1. Restate the question and what a good answer needs.
            2. Search widely; prefer primary sources. Note the date of each source.
            3. Answer in a short brief: **Answer**, **Evidence** (with links), **Where Sources Disagree**, **Confidence** (high, medium or low, with why).
            4. Save longer briefs as a Markdown file in the workspace.
            """
        ),
    ]
}
