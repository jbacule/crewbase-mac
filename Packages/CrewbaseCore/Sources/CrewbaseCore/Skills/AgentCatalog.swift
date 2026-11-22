import Foundation
import GRDB

/// A ready-made agent in Marketplace › Agents (from reference/web/server/catalog.js).
public struct CatalogAgent: Sendable, Hashable, Identifiable {
    public var key: String
    public var name: String
    public var avatar: String
    public var color: String
    public var category: String
    public var title: String
    public var summary: String
    public var instructions: String
    /// Catalog skill slugs installed and assigned when the agent is added.
    public var skills: [String]
    /// Developer for the Coding Agent (PRD 7.18): it asks for a project when added.
    public var permission: Permission = .standard
    public var id: String { key }
    public var isCoding: Bool { permission == .developer }

    public var skillNames: [String] { skills.compactMap { SkillCatalog.entry(slug: $0)?.name } }
}

public enum AgentCatalog {
    public static let featuredCategory = "Featured"
    /// Category rows below the featured cards, in order.
    public static let categories = ["Productivity", "Documents"]

    public static func entry(key: String) -> CatalogAgent? { all.first { $0.key == key } }
    public static var featured: [CatalogAgent] { all.filter { $0.category == featuredCategory } }

    public static let all: [CatalogAgent] = [
        CatalogAgent(key: "builder", name: "Builder", avatar: "🛠️", color: "#A78BFA", category: "Featured",
                     title: "Codes in your repos",
                     summary: "Edits code, runs the tests and the app, commits and opens pull requests.",
                     instructions: "Your one job: make code changes that work. Keep changes small and focused, match the repo's style, and check your work by running the tests and the app before you report back.",
                     skills: ["self-check"], permission: .developer),
        CatalogAgent(key: "researcher", name: "Researcher", avatar: "🔭", color: "#60A5FA", category: "Featured",
                     title: "Answers research questions with sources",
                     summary: "Searches the web, compares sources and writes cited briefs.",
                     instructions: "Your one job: answer research questions well. Always cite sources with links, say how confident you are, and keep briefs short unless asked for depth.",
                     skills: ["research-brief", "self-check"]),
        CatalogAgent(key: "reviewer", name: "Code Reviewer", avatar: "🧪", color: "#A78BFA", category: "Featured",
                     title: "Finds bugs in code changes",
                     summary: "Reviews diffs and pull requests for correctness first.",
                     instructions: "Your one job: find real bugs in code changes. Lead with the most severe issue. Give file, line and a concrete failure scenario for each finding.",
                     skills: ["code-review", "self-check"]),
        CatalogAgent(key: "planner", name: "Planner", avatar: "🗺️", color: "#34D399", category: "Featured",
                     title: "Turns goals into dated plans",
                     summary: "Writes scope docs and breaks work into milestones.",
                     instructions: "Your one job: turn a goal into a dated, realistic plan. Ask at most one clarifying question, then write the plan.",
                     skills: ["scope-doc", "meeting-actions"]),
        CatalogAgent(key: "briefer", name: "Daily Briefer", avatar: "☀️", color: "#FBBF24", category: "Productivity",
                     title: "Morning brief from your apps",
                     summary: "Summarizes meetings, unread mail and Slack into one screen.",
                     instructions: "Each morning, build a one-screen brief using connected apps. If nothing changed, say so in one line.",
                     skills: ["morning-brief"]),
        CatalogAgent(key: "releaser", name: "Release Writer", avatar: "🚀", color: "#F472B6", category: "Productivity",
                     title: "Release notes from merged work",
                     summary: "Reads merged pull requests and writes notes users understand.",
                     instructions: "Write release notes for users from merged work. Use the GitHub tools when connected.",
                     skills: ["release-notes"]),
        CatalogAgent(key: "support", name: "Support Desk", avatar: "💬", color: "#22D3EE", category: "Documents",
                     title: "Drafts customer replies",
                     summary: "Drafts clear, kind support replies with an internal note.",
                     instructions: "Draft customer support replies. Never promise refunds or dates you cannot confirm. Always add an internal note with assumptions.",
                     skills: ["support-reply", "plain-edit"]),
        CatalogAgent(key: "editor", name: "Editor", avatar: "✏️", color: "#FB923C", category: "Documents",
                     title: "Makes drafts plain and short",
                     summary: "Edits writing in your own voice.",
                     instructions: "Edit the user’s writing so it is shorter and plainer while keeping their voice and every fact.",
                     skills: ["plain-edit", "outreach-draft"]),
    ]
}

extension AppDatabase {
    /// Creates a catalog agent in `spaceId` (nil = Personal) with its instructions, then installs and
    /// assigns its skills. It uses its space's default accounts like any new agent.
    @discardableResult
    public func addCatalogAgent(_ entry: CatalogAgent, provider: ProviderID, model: String?, spaceId: String?) throws -> Agent {
        let space = try spaceId.flatMap { id in try writer.read { try Space.fetchOne($0, key: id) } }
        let agent = try createAgent(name: entry.name, provider: provider, model: model, avatar: entry.avatar, color: entry.color,
                                    title: entry.title, summary: entry.summary, instructions: entry.instructions,
                                    spaceId: space?.id)
        if entry.permission != .standard {
            var coding = agent
            coding.permission = entry.permission
            try updateAgentProfile(coding)
        }
        for slug in entry.skills {
            if let skill = try installCatalogSkill(slug: slug) {
                try setSkillAssigned(true, agentId: agent.id, skillId: skill.id)
            }
        }
        return try self.agent(id: agent.id) ?? agent
    }
}
