import Foundation

/// Dev servers and page previews for coding agents (PRD 7.18). Crewbase runs the dev server, so it keeps
/// going between turns and shows in the chat; the preview loads a page off screen and returns a
/// screenshot and the console errors. Like Computer Use, the tool server queues each call for the app.
public enum DevTool: String, CaseIterable, Sendable {
    case startDevServer = "start_dev_server"
    case devServerLogs = "dev_server_logs"
    case stopDevServer = "stop_dev_server"
    case previewPage = "preview_page"

    public static var specs: [ToolSpec] {
        var preview = ToolSpec(name: DevTool.previewPage.rawValue,
                               description: "Load a page (usually your dev server) in Crewbase's own browser and get a screenshot plus any console errors. The screenshot is saved in your workspace; show it to the person with attach_file. Use it to check UI changes.",
                               parameters: [("url", "The page, e.g. http://localhost:5173/")],
                               optional: [("width", "Viewport width in points (default 1280; 390 for a phone)."),
                                          ("height", "Viewport height in points (default 800; 844 for a phone).")],
                               integers: ["width", "height"])
        preview.description += ""
        return [
            ToolSpec(name: DevTool.startDevServer.rawValue,
                     description: "Start the project's dev server in your work folder and keep it running after your turn (the person sees it in the chat and can open or stop it). Returns its first output and URL. Use this instead of running a server in the background yourself.",
                     parameters: [("command", "The command, e.g. npm run dev")],
                     optional: [("url", "The URL it serves, when its output doesn't say (e.g. http://localhost:5173/)")]),
            ToolSpec(name: DevTool.devServerLogs.rawValue, description: "The dev server's latest output.",
                     optional: [("lines", "How many lines (default 60).")], integers: ["lines"]),
            ToolSpec(name: DevTool.stopDevServer.rawValue, description: "Stop this chat's dev server."),
            preview,
        ]
    }
}

/// The dev tools in the tool server: offered to Developer and Full Access agents with a project.
public struct DevTools: Sendable {
    public let database: AppDatabase
    public let agentId: String
    public let threadId: String?
    public let messageId: String?
    public var timeout: TimeInterval = 90
    public var pollInterval: TimeInterval = 0.2

    public init(database: AppDatabase, agentId: String, threadId: String?, messageId: String?) {
        self.database = database
        self.agentId = agentId
        self.threadId = threadId
        self.messageId = messageId
    }

    public static func handles(_ name: String) -> Bool { DevTool(rawValue: name) != nil }

    public func tools() -> [ToolSpec] {
        guard let agent = try? database.agent(id: agentId), agent.permission != .standard else { return [] }
        let thread = threadId.flatMap { try? database.thread(id: $0) }
        guard thread?.isCoding == true || agent.projectPath != nil else { return [] }
        return DevTool.specs
    }

    public func call(_ name: String, arguments: [String: String],
                     notify: @Sendable () -> Void = ComputerTools.postNotification) async -> ToolReply {
        guard DevTool(rawValue: name) != nil else { return ToolReply("Unknown tool: \(name)", isError: true) }
        let request = ComputerRequest(agentId: agentId, threadId: threadId, messageId: messageId, tool: name,
                                      arguments: arguments)
        do {
            try database.enqueueComputerRequest(request)
        } catch {
            return ToolReply("Couldn't reach Crewbase: \(error.localizedDescription)", isError: true)
        }
        notify()
        let deadline = Date().addingTimeInterval(timeout)
        var nudged = Date()
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(pollInterval))
            guard let row = try? database.computerRequest(id: request.id) else { continue }
            switch row.status {
            case .done, .error:
                var reply = ToolReply(row.result ?? "", isError: row.status == .error)
                // The preview stays in the workspace (attach_file shows it); the model gets a copy.
                if let path = row.imagePath, let data = FileManager.default.contents(atPath: path) {
                    reply.imageBase64 = data.base64EncodedString()
                    reply.imageMimeType = path.hasSuffix(".png") ? "image/png" : "image/jpeg"
                }
                _ = try? await database.writer.write { db in try ComputerRequest.deleteOne(db, key: request.id) }
                return reply
            case .pending:
                if Date().timeIntervalSince(nudged) > 2 {
                    notify()
                    nudged = Date()
                }
            case .running:
                break
            }
        }
        try? database.finishComputerRequest(id: request.id, ok: false, result: "timed out")
        return ToolReply("Crewbase didn't answer in time.", isError: true)
    }
}
