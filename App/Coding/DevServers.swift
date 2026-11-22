import AppKit
import CrewbaseCore
import Foundation
import WebKit

/// A coding chat's dev server as the chat header shows it (PRD 7.18).
struct DevServerInfo: Equatable {
    var threadId: String
    var command: String
    var url: String?
    var running: Bool
    var startedAt: Date
}

/// Runs coding chats' dev servers (one per chat) and page previews for the dev tools in the tool server.
/// Servers keep running between turns and stop with the chat's Stop Server, Remove Worktree, or quit.
@MainActor
final class DevServerManager {
    // Touched only on the main actor; the pipe and exit handlers hop there first.
    private final class Server: @unchecked Sendable {
        let process: Process
        var output: [String] = []
        var partial = ""
        var url: String?
        init(process: Process) { self.process = process }
    }

    private unowned let model: AppModel
    private let database: AppDatabase
    private var servers: [String: Server] = [:]
    private var inFlight = Set<String>()
    private let previewer = PagePreviewer()

    init(model: AppModel, database: AppDatabase) {
        self.model = model
        self.database = database
    }

    static let urlPattern = try! NSRegularExpression(
        pattern: #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|[A-Za-z0-9.-]+\.local)(?::\d+)?[^\s"'<>]*"#)

    // MARK: Requests from the tool server

    func handle(_ request: ComputerRequest) {
        guard !inFlight.contains(request.id), (try? database.claimComputerRequest(id: request.id)) == true else { return }
        inFlight.insert(request.id)
        Task { [weak self] in
            guard let self else { return }
            let (ok, text, image) = await self.perform(request)
            try? self.database.finishComputerRequest(id: request.id, ok: ok, result: text, imagePath: image)
            self.inFlight.remove(request.id)
            log.info("Dev tool \(request.tool, privacy: .public) ok=\(ok) \(text.prefix(160), privacy: .public)")
        }
    }

    private func perform(_ request: ComputerRequest) async -> (Bool, String, String?) {
        let args = request.argumentValues
        guard let tool = DevTool(rawValue: request.tool), let agent = model.agent(id: request.agentId) else {
            return (false, "Unknown request.", nil)
        }
        let thread = request.threadId.flatMap { try? database.thread(id: $0) }
        let key = request.threadId ?? agent.id
        switch tool {
        case .startDevServer:
            let command = (args["command"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { return (false, "Give the command, e.g. npm run dev.", nil) }
            let dir = database.runDirectory(agent: agent, thread: thread)
            return await start(key: key, command: command, url: args["url"], in: dir)
        case .devServerLogs:
            guard let server = servers[key] else { return (false, "No dev server is running in this chat.", nil) }
            let lines = Int(args["lines"] ?? "") ?? 60
            return (true, (server.process.isRunning ? "Running" : "Stopped") + ".\n" + server.output.suffix(lines).joined(separator: "\n"), nil)
        case .stopDevServer:
            stop(key: key)
            return (true, "Stopped.", nil)
        case .previewPage:
            guard let url = args["url"].flatMap(URL.init(string:)) else { return (false, "Give a full URL.", nil) }
            let width = Double(args["width"] ?? "") ?? 1280
            let height = Double(args["height"] ?? "") ?? 800
            let folder = URL(fileURLWithPath: agent.workspaceDir).appendingPathComponent("previews", isDirectory: true)
            do {
                let shot = try await previewer.capture(url: url, size: CGSize(width: width, height: height), folder: folder)
                var text = "Screenshot saved at \(shot.path) (\(Int(width))×\(Int(height))). Show it with attach_file."
                text += shot.errors.isEmpty ? "\nNo console errors." : "\nConsole errors:\n" + shot.errors.prefix(20).joined(separator: "\n")
                if let status = shot.status, status >= 400 { text += "\nThe page answered HTTP \(status)." }
                return (true, text, shot.path)
            } catch {
                return (false, "Couldn't load \(url.absoluteString): \(error.localizedDescription)", nil)
            }
        }
    }

    // MARK: Servers

    func info(threadId: String?) -> DevServerInfo? {
        guard let threadId else { return nil }
        return model.devServers[threadId]
    }

    private func start(key: String, command: String, url given: String?, in dir: String) async -> (Bool, String, String?) {
        stop(key: key)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        env["FORCE_COLOR"] = "0"
        env["BROWSER"] = "none"
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let server = Server(process: process)
        server.url = given
        servers[key] = server
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let chunk = PlainTextParser.stripANSI(String(decoding: data, as: UTF8.self))
            Task { @MainActor in self?.append(chunk, key: key, server: server) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.servers[key] === server else { return }
                self.model.devServers[key]?.running = false
            }
        }
        do {
            try process.run()
        } catch {
            servers[key] = nil
            return (false, "Couldn't start \(command): \(error.localizedDescription)", nil)
        }
        model.devServers[key] = DevServerInfo(threadId: key, command: command, url: given, running: true, startedAt: Date())
        log.info("Dev server started pid=\(process.processIdentifier) in \(dir, privacy: .public): \(command, privacy: .public)")
        // Wait until it answers (or says where it is), up to 30 seconds.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, process.isRunning {
            if let url = server.url, await Self.answers(url) { break }
            try? await Task.sleep(for: .milliseconds(400))
        }
        let output = server.output.suffix(25).joined(separator: "\n")
        guard process.isRunning else {
            return (false, "The dev server exited (code \(process.terminationStatus)).\n\(output)", nil)
        }
        if let url = server.url {
            model.devServers[key]?.url = url
            return (true, "Running at \(url). It keeps running after your turn; the person can open or stop it.\n\(output)", nil)
        }
        return (true, "Started, but no URL showed up yet. Pass url if you know it.\n\(output)", nil)
    }

    private func append(_ chunk: String, key: String, server: Server) {
        let text = server.partial + chunk
        var lines = text.components(separatedBy: "\n")
        server.partial = lines.removeLast()
        server.output.append(contentsOf: lines)
        if server.output.count > 400 { server.output.removeFirst(server.output.count - 400) }
        if server.url == nil {
            let joined = lines.joined(separator: "\n")
            if let match = Self.urlPattern.firstMatch(in: joined, range: NSRange(joined.startIndex..., in: joined)),
               let range = Range(match.range, in: joined) {
                server.url = String(joined[range]).replacingOccurrences(of: "0.0.0.0", with: "localhost")
                model.devServers[key]?.url = server.url
            }
        }
    }

    func stop(key: String) {
        guard let server = servers.removeValue(forKey: key) else { return }
        Self.killTree(server.process.processIdentifier)
        model.devServers[key] = nil
        log.info("Dev server stopped for \(key, privacy: .public)")
    }

    func stopAll() {
        for key in servers.keys { stop(key: key) }
    }

    /// Stops a process and everything it started (npm starts node, and so on).
    static func killTree(_ pid: pid_t) {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-A", "-o", "pid=,ppid="]
        let out = Pipe()
        ps.standardOutput = out
        try? ps.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        var children: [pid_t: [pid_t]] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ").compactMap { pid_t($0) }
            if parts.count == 2 { children[parts[1], default: []].append(parts[0]) }
        }
        var order: [pid_t] = []
        var stack = [pid]
        while let next = stack.popLast() {
            order.append(next)
            stack.append(contentsOf: children[next] ?? [])
        }
        for target in order.reversed() { kill(target, SIGTERM) }
    }

    static func answers(_ url: String) async -> Bool {
        guard let target = URL(string: url) else { return false }
        var request = URLRequest(url: target, timeoutInterval: 2)
        request.httpMethod = "GET"
        return (try? await URLSession.shared.data(for: request)) != nil
    }
}

/// Loads a page off screen in WebKit and saves a PNG, collecting console errors.
@MainActor
final class PagePreviewer: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    struct Shot {
        var path: String
        var errors: [String]
        var status: Int?
    }

    private var errors: [String] = []
    private var finished: CheckedContinuation<Void, Error>?
    private var status: Int?

    func capture(url: URL, size: CGSize, folder: URL) async throws -> Shot {
        errors = []
        status = nil
        let config = WKWebViewConfiguration()
        let script = """
        (function() {
          const send = (m) => { try { window.webkit.messageHandlers.crewbase.postMessage(String(m)); } catch (e) {} };
          const err = console.error; console.error = function() { send(Array.from(arguments).join(' ')); err.apply(console, arguments); };
          window.addEventListener('error', (e) => send((e.message || 'Error') + (e.filename ? ' (' + e.filename + ':' + e.lineno + ')' : '')));
          window.addEventListener('unhandledrejection', (e) => send('Unhandled rejection: ' + (e.reason && e.reason.message || e.reason)));
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.add(self, name: "crewbase")
        let web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
        web.navigationDelegate = self
        // Off screen, so it renders without showing.
        let window = NSWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.orderBack(nil)
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "crewbase")
            window.orderOut(nil)
            window.close()
        }
        web.load(URLRequest(url: url, timeoutInterval: 20))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            finished = continuation
        }
        // Let scripts render.
        try? await Task.sleep(for: .milliseconds(900))
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(origin: .zero, size: size)
        let image = try await web.takeSnapshot(configuration: snapshot)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let file = folder.appendingPathComponent("preview-\(stamp).png")
        try png.write(to: file)
        return Shot(path: file.path, errors: errors, status: status)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished?.resume()
        finished = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finished?.resume(throwing: error)
        finished = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finished?.resume(throwing: error)
        finished = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            status = http.statusCode
        }
        return .allow
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let text = message.body as? String { errors.append(String(text.prefix(400))) }
    }
}
