#if DEBUG
import AppKit
import CrewbaseCore
import Foundation
import LocalAuthentication
import Security

/// Phase 9 debug launch arguments:
///   -debugReadVault "Name|expected"   read a vault item's secret with Keychain UI disallowed and log
///                                     whether it matched (never the value): checks a rebuild reads
///                                     items without a Keychain prompt
///   -debugAbout YES                   open the About window
///   -debugShortcuts YES               show the Keyboard Shortcuts sheet
///   -debugSelectAgentStep next|prev   run Next / Previous Agent once
///   -debugNudgeStep "dx,dy[,shift]"   nudge the selected workflow step like the arrow keys
///   -debugConnectStep "Target Title"  connect the selected step to another step (Connect To…)
///   -debugAppearance light|dark       force the app's appearance (for light and dark snapshots)
///   -debugScrollSettings bottom      scroll the Settings window's page to the end (for snapshots)
///   -debugLaunchMetrics YES           log time from process start to the main window, and CPU time
extension DebugAutomation {
    static let phase9Keys = ["debugReadVault", "debugAbout", "debugShortcuts", "debugSelectAgentStep",
                             "debugNudgeStep", "debugConnectStep", "debugLaunchMetrics", "debugAppearance", "debugScrollSettings"]

    static func runPhase9(_ model: AppModel, defaults: UserDefaults) async {
        if let look = defaults.string(forKey: "debugAppearance") {
            NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua)
            try? await Task.sleep(for: .milliseconds(300))
        }
        if let arg = defaults.string(forKey: "debugReadVault") {
            let parts = arg.components(separatedBy: "|")
            if let item = model.vaultItems.first(where: { $0.name.caseInsensitiveCompare(parts[0]) == .orderedSame }) {
                let key = VaultItem.secretKey(id: item.id)
                let (status, value) = readWithoutUI(key)
                let matched = parts.count > 1 ? (value == parts[1]) : (value != nil)
                log.info("debug: vault read (no UI) \(item.name, privacy: .public) status=\(status) matched=\(matched)")
                // The app's normal read path, timed: a Keychain approval prompt would block it.
                let started = Date()
                let plain = await Task.detached { KeychainStore().secret(key) }.value
                let seconds = Date().timeIntervalSince(started)
                log.info("debug: vault read (normal) matched=\(parts.count > 1 ? plain == parts[1] : plain != nil) seconds=\(String(format: "%.3f", seconds), privacy: .public)")
            } else {
                log.info("debug: vault read: no item named \(parts[0], privacy: .public)")
            }
        }
        if let step = defaults.string(forKey: "debugSelectAgentStep") {
            model.selectAdjacentAgent(forward: step != "prev")
            log.info("debug: selected agent \(model.selectedAgent?.name ?? "-", privacy: .public)")
        }
        if let editor = model.workflowEditor {
            if let arg = defaults.string(forKey: "debugNudgeStep"), let node = editor.selectedNode {
                let parts = arg.split(separator: ",").map(String.init)
                let dx = CGFloat(Double(parts.first ?? "0") ?? 0)
                let dy = CGFloat(Double(parts.count > 1 ? parts[1] : "0") ?? 0)
                let before = node.position
                editor.nudgeSelection(dx: dx, dy: dy, large: parts.count > 2)
                let after = editor.selectedNode?.position
                log.info("debug: nudged \(node.title, privacy: .public) from \(before.x),\(before.y) to \(after?.x ?? 0),\(after?.y ?? 0)")
            }
            if let title = defaults.string(forKey: "debugConnectStep"), let node = editor.selectedNode,
               let target = editor.graph.connectableTargets(from: node.id, handle: nil)
                   .first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
                editor.connect(source: node.id, handle: node.type == .condition ? WorkflowBranch.no.rawValue : nil,
                               target: target.id)
                log.info("debug: connected \(node.title, privacy: .public) -> \(target.title, privacy: .public) edges=\(editor.graph.edges.count)")
            }
        }
        if defaults.bool(forKey: "debugShortcuts") {
            model.showKeyboardShortcuts()
            try? await Task.sleep(for: .milliseconds(500))
        }
        if defaults.bool(forKey: "debugAbout") {
            model.showAbout()
            try? await Task.sleep(for: .milliseconds(800))
        }
        if defaults.string(forKey: "debugScrollSettings") != nil {
            try? await Task.sleep(for: .milliseconds(800))
            // Settings is a panel in the main window; this scrolls every scroll view there, chat included.
            for window in NSApp.windows where window.isVisible && model.settingsOpen && window === model.mainWindow {
                for scroll in scrollViews(in: window.contentView) {
                    guard let doc = scroll.documentView else { continue }
                    let y = max(0, doc.bounds.height - scroll.contentView.bounds.height)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? y : 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        if defaults.bool(forKey: "debugLaunchMetrics") { logLaunchMetrics() }
    }

    private static func scrollViews(in view: NSView?) -> [NSScrollView] {
        guard let view else { return [] }
        return (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// Reads a Crewbase Keychain item but fails instead of prompting when access needs approval.
    private static func readWithoutUI(_ key: String) -> (OSStatus, String?) {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: KeychainStore.service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        query[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, (item as? Data).flatMap { String(data: $0, encoding: .utf8) })
    }

    /// Wall time from process start to now, plus the process's CPU time so far.
    static func logLaunchMetrics() {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        let elapsed = Date().timeIntervalSince1970 - started
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        log.info("debug: launch metrics sinceStart=\(String(format: "%.3f", elapsed), privacy: .public)s cpu=\(String(format: "%.3f", cpu), privacy: .public)s windowVisible=\(NSApp.windows.contains { $0.isVisible })")
    }
}

#endif
