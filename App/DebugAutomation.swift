#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Debug-only launch arguments that drive the app without clicking, for smoke tests:
///   -debugModel codex:gpt-6-luna[:low]   switch the selected agent's provider, model and effort
///   -debugAccount <account id>|default   set the selected agent's account
///   -debugSend "first||second"           send messages in order, each after the previous run ends
///   -debugStopAfter 2                    stop the last message's run after N seconds
///   -debugTestConnection claude,codex    run Test Connection for each provider in order
///   -debugSettings providers:claude      open Settings at a section (and provider)
///   -debugAddAccountSheet claude         show the Add Account sheet (ready state; nothing is run)
///   -debugRingPopover YES                show the first usage ring's popover
///   -debugReport /tmp/report.json        write Test Connection results and ring data as JSON
///   -debugSnapshot /tmp/shot.png         write PNGs of the main window (and other open windows as
///                                        shot-2.png, shot-3.png, …) when done
@MainActor
enum DebugAutomation {
    static func run(_ model: AppModel) {
        let defaults = UserDefaults.standard
        let modelArg = defaults.string(forKey: "debugModel")
        let accountArg = defaults.string(forKey: "debugAccount")
        let sendArg = defaults.string(forKey: "debugSend")
        let stopAfter = defaults.double(forKey: "debugStopAfter")
        let testArg = defaults.string(forKey: "debugTestConnection")
        let settingsArg = defaults.string(forKey: "debugSettings")
        let popover = defaults.bool(forKey: "debugRingPopover")
        let sheetArg = defaults.string(forKey: "debugAddAccountSheet")
        let snapshot = defaults.string(forKey: "debugSnapshot")
        let report = defaults.string(forKey: "debugReport")
        guard modelArg != nil || accountArg != nil || sendArg != nil || testArg != nil || settingsArg != nil
                || popover || snapshot != nil else { return }
        Task {
            while model.selectedAgent == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let agent = model.selectedAgent else { return }
            if let modelArg {
                let parts = modelArg.split(separator: ":").map(String.init)
                if parts.count >= 2, let provider = ProviderID(rawValue: parts[0]) {
                    let effort = parts.count >= 3 ? parts[2] : agent.effort
                    model.setModel(agentId: agent.id, provider: provider, model: parts[1], effort: effort)
                    log.info("debug: model set to \(modelArg, privacy: .public)")
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            if let accountArg {
                model.setAgentAccount(agentId: agent.id, accountId: accountArg == "default" ? nil : accountArg)
                log.info("debug: account set to \(accountArg, privacy: .public)")
                try? await Task.sleep(for: .milliseconds(300))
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
            // Wait for detection so tests and screenshots see real provider state.
            while model.providers.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            for name in (testArg ?? "").split(separator: ",") {
                guard let provider = ProviderID(rawValue: String(name)) else { continue }
                model.testConnection(provider)
                while model.testResults[provider] == .running || model.testResults[provider] == nil {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            if let settingsArg {
                let parts = settingsArg.split(separator: ":").map(String.init)
                let section = SettingsSection(rawValue: parts[0]) ?? .providers
                model.openSettings(section, provider: parts.count > 1 ? ProviderID(rawValue: parts[1]) : nil)
                log.info("debug: settings opened at \(settingsArg, privacy: .public)")
            }
            if let sheetArg, let provider = ProviderID(rawValue: sheetArg) {
                try? await Task.sleep(for: .milliseconds(500))
                model.settingsSheet = .addAccount(SignInFlow(provider: provider))
            }
            if popover {
                while model.checkingSignIn { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1))
                model.debugPopoverAccountId = model.ringAccounts.first?.id
                log.info("debug: ring popover for \(model.debugPopoverAccountId ?? "-", privacy: .public)")
            }
            if let snapshot {
                try? await Task.sleep(for: .seconds(2.5))
                writeSnapshots(to: snapshot)
            }
            if let report { writeReport(model, to: report) }
            log.info("debug: automation finished")
        }
    }

    private static func writeReport(_ model: AppModel, to path: String) {
        var tests: [String: Any] = [:]
        for (provider, state) in model.testResults {
            guard case .finished(let r) = state else { continue }
            tests[provider.rawValue] = ["ok": r.ok, "reply": r.reply, "error": r.error ?? NSNull(),
                                        "model": r.model, "ms": r.durationMs]
        }
        let rings = model.ringAccounts.map { account -> [String: Any] in
            let usage = AccountUsage(account)
            return ["provider": account.provider.rawValue, "account": account.isSystem ? "system" : account.id,
                    "fiveHour": usage.fiveHourUsed() ?? NSNull(), "weekly": usage.weeklyUsed() ?? NSNull(),
                    "reported": usage.reported, "agents": model.agentCount(using: account),
                    "signIn": model.signIn[account.id]?.state.rawValue ?? "unchecked"]
        }
        let object: [String: Any] = ["tests": tests, "rings": rings]
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private static func writeSnapshots(to path: String) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width > 40 }
        let main = windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } ?? windows.first
        let ordered = (main.map { [$0] } ?? []) + windows.filter { $0 !== main }
        let base = (path as NSString).deletingPathExtension
        let ext = (path as NSString).pathExtension.isEmpty ? "png" : (path as NSString).pathExtension
        for (index, window) in ordered.enumerated() {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            let target = index == 0 ? path : "\(base)-\(index + 1).\(ext)"
            try? data.write(to: URL(fileURLWithPath: target))
            log.info("debug: snapshot written \(target, privacy: .public) (\(window.title, privacy: .public))")
        }
    }
}
#endif
