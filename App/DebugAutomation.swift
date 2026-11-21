#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Debug-only launch arguments that drive the chat without clicking, for smoke tests:
///   -debugModel codex:gpt-6-luna    switch the selected agent's provider and model
///   -debugSend "first||second"      send messages in order, each after the previous run ends
///   -debugStopAfter 2               stop the last message's run after N seconds
///   -debugSnapshot /tmp/shot.png    write a PNG of the main window when done
@MainActor
enum DebugAutomation {
    static func run(_ model: AppModel) {
        let defaults = UserDefaults.standard
        let modelArg = defaults.string(forKey: "debugModel")
        let sendArg = defaults.string(forKey: "debugSend")
        let stopAfter = defaults.double(forKey: "debugStopAfter")
        let snapshot = defaults.string(forKey: "debugSnapshot")
        guard modelArg != nil || sendArg != nil || snapshot != nil else { return }
        Task {
            while model.selectedAgent == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let agent = model.selectedAgent else { return }
            if let modelArg {
                let parts = modelArg.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2, let provider = ProviderID(rawValue: parts[0]) {
                    model.setModel(agentId: agent.id, provider: provider, model: parts[1], effort: agent.effort)
                    log.info("debug: model set to \(modelArg, privacy: .public)")
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            let messages = (sendArg ?? "").components(separatedBy: "||").filter { !$0.isEmpty }
            for (index, text) in messages.enumerated() {
                if index > 0 { try? await Task.sleep(for: .milliseconds(500)) }
                model.send(text)
                log.info("debug: sent message \(index + 1, privacy: .public)")
                try? await Task.sleep(for: .milliseconds(300))
                if index == messages.count - 1, stopAfter > 0 {
                    try? await Task.sleep(for: .seconds(stopAfter))
                    model.stop()
                    log.info("debug: stop requested")
                }
                while model.isThreadBusy(model.selectedThreadId) {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            if let snapshot {
                try? await Task.sleep(for: .seconds(2.5))
                writeSnapshot(to: snapshot)
            }
            log.info("debug: automation finished")
        }
    }

    private static func writeSnapshot(to path: String) {
        guard let view = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            log.info("debug: snapshot written")
        }
    }
}
#endif
