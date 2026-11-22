import AppKit
import CrewbaseCore
import CrewbaseMobileKit
import Foundation
import UserNotifications

/// Posts Crewbase's notifications (PRD 7.15): a task needs you or failed, a routine failed and, from
/// Phase 8, workflow approvals. Permission is asked the first time something needs to be posted, never
/// at launch. Clicking a notification opens the screen it is about.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Kind: String {
        case taskNeedsYou, taskFailed, routineFailed, workflowApproval
        /// A chat reply nobody was looking at (Notify Me, PRD 7.3.4).
        case reply
        /// Settings › General › Notifications › Send Test.
        case test
    }

    /// Settings › General › Notifications (UserDefaults keys).
    static let desktopKey = "notifications.desktop"
    static let previewKey = "notifications.preview"
    static let taskSoundKey = "notifications.taskSound"
    /// System sounds offered for Play a Sound When a Task Finishes ("" is None).
    static let taskSounds = ["", "Glass", "Ping", "Pop", "Purr", "Hero", "Submarine", "Tink"]

    static var desktopOn: Bool { UserDefaults.standard.object(forKey: desktopKey) as? Bool ?? true }
    static var previewOn: Bool { UserDefaults.standard.object(forKey: previewKey) as? Bool ?? true }

    /// Plays the chosen sound when a task finishes.
    static func playTaskSound() {
        let name = UserDefaults.standard.string(forKey: taskSoundKey) ?? ""
        guard !name.isEmpty else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    /// What a click opens, carried in the notification's user info.
    struct Target: Equatable {
        var kind: Kind
        var agentId: String?
        var threadId: String?
        var routineId: String?
        var workflowId: String?
        var runId: String?

        var userInfo: [String: String] {
            var info = ["kind": kind.rawValue]
            if let agentId { info["agentId"] = agentId }
            if let threadId { info["threadId"] = threadId }
            if let routineId { info["routineId"] = routineId }
            if let workflowId { info["workflowId"] = workflowId }
            if let runId { info["runId"] = runId }
            return info
        }

        init(kind: Kind, agentId: String? = nil, threadId: String? = nil, routineId: String? = nil,
             workflowId: String? = nil, runId: String? = nil) {
            self.kind = kind
            self.agentId = agentId
            self.threadId = threadId
            self.routineId = routineId
            self.workflowId = workflowId
            self.runId = runId
        }

        init?(userInfo: [AnyHashable: Any]) {
            guard let raw = userInfo["kind"] as? String, let kind = Kind(rawValue: raw) else { return nil }
            self.init(kind: kind, agentId: userInfo["agentId"] as? String, threadId: userInfo["threadId"] as? String,
                      routineId: userInfo["routineId"] as? String, workflowId: userInfo["workflowId"] as? String,
                      runId: userInfo["runId"] as? String)
        }
    }

    /// The last request handed to the system, for debug logs and checks.
    private(set) var lastRequest: (id: String, title: String, body: String, target: Target)?
    private(set) var authorization: String = "unknown"
    private let open: @MainActor (Target) -> Void
    private let isShowing: @MainActor (Target) -> Bool

    /// UNUserNotificationCenter needs a real app bundle; `swift test` and previews have none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    init(open: @escaping @MainActor (Target) -> Void, isShowing: @escaping @MainActor (Target) -> Bool) {
        self.open = open
        self.isShowing = isShowing
        super.init()
    }

    /// Becomes the delegate so clicks reach the app, including a click that launched it.
    func install() {
        center?.delegate = self
    }

    func post(title: String, body: String, target: Target) {
        guard let center else { return }
        guard Self.desktopOn || target.kind == .test else {
            log.info("Notification \(target.kind.rawValue, privacy: .public) skipped: Desktop Notifications is off")
            return
        }
        let id = UUID().uuidString
        let shown = Self.previewOn || target.kind == .test ? body : String(localized: "Open Crewbase to see it.")
        lastRequest = (id, title, shown, target)
        log.info("Notification \(target.kind.rawValue, privacy: .public) requested title=\(title, privacy: .public)")
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = shown
        content.sound = .default
        content.userInfo = target.userInfo
        content.threadIdentifier = target.kind.rawValue
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        Task { [weak self] in
            let granted = await self?.ensureAuthorized() ?? false
            guard granted else {
                log.info("Notification \(target.kind.rawValue, privacy: .public) not posted: not authorized")
                return
            }
            do {
                try await center.add(request)
                log.info("Notification \(target.kind.rawValue, privacy: .public) posted id=\(id, privacy: .public)")
            } catch {
                log.error("Notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Asks for permission the first time; later calls read the saved answer.
    private func ensureAuthorized() async -> Bool {
        guard let center else { return false }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            authorization = "authorized"
            return true
        case .denied:
            authorization = "denied"
            return false
        default:
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                authorization = granted ? "authorized" : "denied"
                log.info("Notification permission requested granted=\(granted)")
                return granted
            } catch {
                authorization = "error: \(error.localizedDescription)"
                log.error("Notification permission failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
    }

    // MARK: UNUserNotificationCenterDelegate (called on any queue)

    /// Carries a completion handler to the main actor.
    private struct Reply<T>: @unchecked Sendable {
        let call: (T) -> Void
    }

    private nonisolated static func strings(_ info: [AnyHashable: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in info {
            if let key = key as? String, let value = value as? String { out[key] = value }
        }
        return out
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let info = Self.strings(notification.request.content.userInfo)
        let reply = Reply(call: completionHandler)
        Task { @MainActor in
            // No banner for the chat the person is already looking at.
            if let target = Target(userInfo: info), self.isShowing(target) {
                reply.call([])
            } else {
                reply.call([.banner, .sound, .list])
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = Self.strings(response.notification.request.content.userInfo)
        let isDefault = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        let reply = Reply<Void>(call: { _ in completionHandler() })
        Task { @MainActor in
            if isDefault, let target = Target(userInfo: info) { self.open(target) }
            reply.call(())
        }
    }
}

extension AppModel {
    func installNotifier() {
        let notifier = Notifier(open: { [weak self] in self?.openNotification($0) },
                                isShowing: { [weak self] target in
                                    guard let self, let agentId = target.agentId, let threadId = target.threadId else {
                                        return false
                                    }
                                    return self.isShowing(threadId: threadId, agentId: agentId)
                                })
        notifier.install()
        self.notifier = notifier
    }

    /// A clicked notification: the task's or routine run's chat, or the routine on Schedule.
    func openNotification(_ target: Notifier.Target) {
        log.info("Notification clicked kind=\(target.kind.rawValue, privacy: .public)")
        if target.kind == .workflowApproval {
            if let id = target.workflowId, workflows.contains(where: { $0.id == id }) {
                openWorkflow(id: id, showRuns: true)
            } else {
                area = .workflows
            }
            showMainWindow()
        } else if target.kind == .test {
            showMainWindow()
        } else if let agentId = target.agentId, agent(id: agentId) != nil, let threadId = target.threadId {
            openInMainWindow(agentId: agentId, threadId: threadId)
        } else if target.kind == .routineFailed || target.kind == .taskFailed {
            area = target.kind == .routineFailed ? .schedule : .tasks
            showMainWindow()
        } else {
            area = .tasks
            showMainWindow()
        }
    }

    /// Posts the Needs You or Failed notification for a task that just ended.
    func taskEnded(_ task: TaskRecord, status: TaskStatus, summary: String) {
        if status == .needsYou { Notifier.playTaskSound() }
        guard status == .needsYou || status == .failed, let agent = agent(id: task.agentId) else { return }
        guard NotifyPolicy.shouldNotify(agent.notifyLevel, status == .needsYou ? .taskNeedsYou : .taskFailed) else {
            log.info("Notification skipped: \(agent.name, privacy: .public) Notify Me is \(agent.notifyLevel.rawValue, privacy: .public)")
            return
        }
        mobileBridge?.push(title: status == .needsYou ? String(localized: "\(agent.name) finished a task") : String(localized: "\(agent.name)'s task failed"),
                           body: String(localized: "Tap to see the result."), kind: .task)
        let title = status == .needsYou ? String(localized: "\(agent.name) finished a task")
                                        : String(localized: "\(agent.name)'s task failed")
        let body = summary.isEmpty ? task.prompt : summary
        notifier?.post(title: title, body: body,
                       target: .init(kind: status == .needsYou ? .taskNeedsYou : .taskFailed, agentId: agent.id,
                                     threadId: task.threadId))
    }
}
