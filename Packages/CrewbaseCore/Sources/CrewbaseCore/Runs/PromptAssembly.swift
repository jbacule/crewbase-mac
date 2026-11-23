import Foundation

public struct AssembledPrompt: Sendable {
    public var system: String
    /// Skills assigned to the agent at run time.
    public var skills: [Skill]
}

extension AppDatabase {
    /// The system prompt a run of `agent` gets right now: its memories, its space's brief and shared
    /// memories, the apps it can use (Claude) and, for providers without native skills, its skill bodies.
    public func assemblePrompt(for agent: Agent, toolServerAvailable: Bool, thread: ChatThread? = nil,
                               now: Date = Date()) -> AssembledPrompt {
        let memories = ((try? memories(agentId: agent.id)) ?? []).map(\.text)
        let space = (try? agent.spaceId.flatMap { try self.space(id: $0) }) ?? nil
        let context = space.map { space in
            SpacePromptContext(name: space.name, brief: space.brief,
                               memories: ((try? spaceMemories(spaceId: space.id)) ?? []).map(\.text))
        }
        let skills = (try? assignedSkills(agentId: agent.id)) ?? []
        let apps = AppResolution.promptLines((try? resolvedAppConnections(for: agent)) ?? [:])
        let timeZone = (try? setting(SettingKey.timezone, as: String.self)).flatMap(TimeZone.init(identifier:)) ?? .current
        let system = SystemPromptBuilder.build(agent: agent, workspace: agent.workspaceDir, memories: memories,
                                               timeZone: timeZone, now: now, space: context,
                                               connectedApps: apps,
                                               toolServerAvailable: toolServerAvailable && agent.provider == .claude,
                                               skills: skills.map { ($0.name, $0.body) },
                                               sharedFolder: paths.sharedDir.path,
                                               coding: codingContext(agent: agent, thread: thread))
        return AssembledPrompt(system: system, skills: skills)
    }

    /// The repo a run of `agent` in `thread` codes in: the coding chat's folder, else the agent's project.
    public func codingContext(agent: Agent, thread: ChatThread?) -> CodingPromptContext? {
        if let thread, let project = thread.projectPath, let dir = thread.workDir {
            let channel = (try? thread.handoffChannelId.flatMap { try self.channel(id: $0) }) ?? nil
            return CodingPromptContext(workDir: dir, projectName: URL(fileURLWithPath: project).lastPathComponent,
                                       branch: thread.branch, baseBranch: thread.baseBranch,
                                       isWorktree: thread.worktreePath != nil, handoffChannel: channel?.name,
                                       keepsPlan: agent.permission == .developer)
        }
        guard agent.permission != .standard, let project = agent.projectPath,
              FileManager.default.fileExists(atPath: project) else { return nil }
        return CodingPromptContext(workDir: project, projectName: URL(fileURLWithPath: project).lastPathComponent,
                                   branch: Worktree.currentBranch(project), keepsPlan: agent.permission == .developer)
    }

    /// The folder a run starts in: a coding chat's worktree or repo, else the agent's project (Developer
    /// or Full Access), else its workspace.
    public func runDirectory(agent: Agent, thread: ChatThread?) -> String {
        if let dir = thread?.workDir, FileManager.default.fileExists(atPath: dir) { return dir }
        if thread?.channelId == nil, agent.permission != .standard, let project = agent.projectPath,
           FileManager.default.fileExists(atPath: project) { return project }
        return agent.workspaceDir
    }
}
