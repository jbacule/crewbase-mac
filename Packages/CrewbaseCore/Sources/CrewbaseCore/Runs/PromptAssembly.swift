import Foundation

public struct AssembledPrompt: Sendable {
    public var system: String
    /// Skills assigned to the agent at run time.
    public var skills: [Skill]
}

extension AppDatabase {
    /// The system prompt a run of `agent` gets right now: its memories, its space's brief and shared
    /// memories, the apps it can use (Claude) and, for providers without native skills, its skill bodies.
    public func assemblePrompt(for agent: Agent, toolServerAvailable: Bool, now: Date = Date()) -> AssembledPrompt {
        let memories = ((try? memories(agentId: agent.id)) ?? []).map(\.text)
        let space = (try? agent.spaceId.flatMap { try self.space(id: $0) }) ?? nil
        let context = space.map { space in
            SpacePromptContext(name: space.name, brief: space.brief,
                               memories: ((try? spaceMemories(spaceId: space.id)) ?? []).map(\.text))
        }
        let skills = (try? assignedSkills(agentId: agent.id)) ?? []
        let apps = AppResolution.promptLines((try? resolvedApps(for: agent)) ?? [:])
        let timeZone = (try? setting(SettingKey.timezone, as: String.self)).flatMap(TimeZone.init(identifier:)) ?? .current
        let system = SystemPromptBuilder.build(agent: agent, workspace: agent.workspaceDir, memories: memories,
                                               timeZone: timeZone, now: now, space: context,
                                               connectedApps: apps,
                                               toolServerAvailable: toolServerAvailable && agent.provider == .claude,
                                               skills: skills.map { ($0.name, $0.body) },
                                               sharedFolder: paths.sharedDir.path)
        return AssembledPrompt(system: system, skills: skills)
    }
}
