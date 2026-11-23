#if DEBUG
import AppKit
import CrewbaseCore
import CrewbaseSpeech
import Foundation

/// Phase 18 debug launch arguments (speech to text, PRD 7.21). Pair with `-debugSpeechFile <audio>` so
/// dictation plays that file through the live recognizer instead of the microphone.
///   -debugP18Steps "step ;; step ;; …"
///     agent:Name                 makes a Standard agent (default provider) if missing, and opens its chat
///     open:Name                  opens the agent's chat in the main window
///     type:Name|<text>           puts text in the agent's composer
///     dictate:Name | dictate:dock    starts dictation in the agent's chat composer, or the dock's
///     stop | return | cancel     the mic button, Return (stops) and Esc (restores the text)
///     ptt:down | ptt:up          push to talk pressed and released
///     sendOnRelease:on|off
///     global                     the global voice shortcut (Dictate to Last Agent)
///     attach:Name|<file>         attaches a file to the agent's composer
///     send:Name|<text>           sends to the agent's main chat (with pending files) and waits for the reply
///     draft:Name | draft:dock    logs the composer's text
///     settings                   opens Settings › This Computer › Voice
///     engine:apple | engine:whisper|<model id>   picks the engine (download:<model id> downloads one)
///     log | snap:<png> | wait:<ms>
extension DebugAutomation {
    static let phase18Keys = ["debugP18Steps"]

    static func runPhase18(_ model: AppModel, defaults: UserDefaults) async {
        guard let raw = defaults.string(forKey: "debugP18Steps") else { return }
        try? await Task.sleep(for: .milliseconds(1500))
        for step in raw.components(separatedBy: ";;").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let kv = step.split(separator: ":", maxSplits: 1).map(String.init)
            let arg = kv.count > 1 ? kv[1] : ""
            log.info("debug: p18 step \(step.prefix(160), privacy: .public)")
            await p18Step(kv[0], arg, model: model)
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private static func p18Agent(_ name: String, _ model: AppModel) -> Agent? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }?.agent
    }

    private static func p18Key(_ arg: String, _ model: AppModel) -> String? {
        if arg == "dock" { return DictationKeys.dock }
        return p18Agent(arg, model).map { DictationKeys.chat($0.id) }
    }

    @MainActor private static func p18Step(_ name: String, _ arg: String, model: AppModel) async {
        let parts = arg.components(separatedBy: "|")
        let speech = model.speech
        switch name {
        case "agent":
            if p18Agent(parts[0], model) == nil { _ = model.createAgent(name: parts[0], openSettings: false) }
            try? await Task.sleep(for: .milliseconds(600))
            fallthrough
        case "open":
            guard let agent = p18Agent(parts[0], model) else { return }
            model.showMainWindow()
            NSApp.activate()
            model.settingsOpen = false
            model.area = .agents
            model.selectAgent(agent.id)
            model.inspectorOpen = false
            try? await Task.sleep(for: .milliseconds(900))
        case "type":
            guard let key = p18Key(parts[0], model) else { return }
            speech.debugSetText(key, parts.count > 1 ? parts[1...].joined(separator: "|") : "")
        case "dictate":
            guard let key = p18Key(arg, model) else { return }
            speech.start(key)
            for _ in 0..<50 where speech.phase == .starting { try? await Task.sleep(for: .milliseconds(100)) }
            log.info("debug: p18 dictating phase=\(String(describing: speech.phase), privacy: .public) failure=\(speech.failure?.message ?? "-", privacy: .public)")
        case "stop", "return":
            speech.stop()
            await p18Idle(speech)
        case "cancel":
            speech.cancel()
            await p18Idle(speech)
        case "ptt":
            speech.debugPushToTalk(down: arg == "down")
            if arg == "up" { await p18Idle(speech) }
        case "sendOnRelease":
            speech.update { $0.sendOnRelease = arg == "on" }
        case "global":
            model.performGlobalShortcut(.dictate)
            try? await Task.sleep(for: .milliseconds(1500))
            log.info("debug: p18 global dock=\(model.dock?.isExpanded == true) agent=\(model.dock?.agentId.flatMap { model.agent(id: $0)?.name } ?? "-", privacy: .public) key=\(speech.activeKey ?? "-", privacy: .public) phase=\(String(describing: speech.phase), privacy: .public)")
        case "attach":
            guard let agent = p18Agent(parts[0], model), parts.count > 1 else { return }
            model.attach([URL(fileURLWithPath: parts[1])], agentId: agent.id)
            try? await Task.sleep(for: .milliseconds(400))
        case "send":
            guard let agent = p18Agent(parts[0], model) else { return }
            model.refreshMainThread(agent.id)
            let text = parts.count > 1 ? parts[1...].joined(separator: "|") : ""
            guard let thread = model.send(text, agentId: agent.id, threadId: model.mainThreadByAgent[agent.id],
                                          onError: { log.error("debug: p18 send error \($0, privacy: .public)") }) else { return }
            await p18WaitRun(model, thread)
        case "draft":
            guard let key = p18Key(arg, model) else { return }
            log.info("debug: p18 draft \(arg, privacy: .public)=\(speech.debugText(key) ?? "<none>", privacy: .public)")
        case "settings":
            model.openSettings(.voice)
            try? await Task.sleep(for: .milliseconds(1200))
        case "engine":
            speech.update {
                $0.engine = parts[0] == "whisper" ? .whisper : .apple
                if parts.count > 1 { $0.whisperModel = parts[1] }
            }
        case "download":
            speech.download(WhisperModel.named(arg))
            for _ in 0..<1200 where speech.downloading != nil { try? await Task.sleep(for: .milliseconds(250)) }
            log.info("debug: p18 downloaded \(arg, privacy: .public) installed=\(speech.installedWhisper.sorted().joined(separator: ","), privacy: .public) error=\(speech.whisperError ?? "-", privacy: .public)")
        case "voice":
            // voice:readAloud|on  voice:autoStop|3  voice:fillers|on  voice:enabled|off
            speech.update { s in
                let on = parts.count > 1 && parts[1] == "on"
                switch parts[0] {
                case "readAloud": s.readAloud.enabled = on
                case "autoStop": s.autoStopSeconds = Double(parts.count > 1 ? parts[1] : "0") ?? 0
                case "fillers": s.removeFillerWords = on
                case "sounds": s.sounds = on
                case "enabled": s.enabled = on
                default: break
                }
            }
        case "log":
            log.info("debug: p18 speech phase=\(String(describing: speech.phase), privacy: .public) key=\(speech.activeKey ?? "-", privacy: .public) mic=\(speech.microphone.rawValue, privacy: .public) speech=\(speech.speechPermission.rawValue, privacy: .public) model=\(String(describing: speech.modelStatus), privacy: .public) locale=\(speech.settings.localeIdentifier ?? "system", privacy: .public) ptt=\(speech.settings.pushToTalk?.display ?? "off", privacy: .public) sendOnRelease=\(speech.settings.sendOnRelease) enabled=\(speech.settings.enabled) engine=\(speech.settings.engine.rawValue, privacy: .public) whisper=\(speech.settings.whisperModel, privacy: .public) installed=\(speech.installedWhisper.sorted().joined(separator: ","), privacy: .public) island=\(model.islandItems.map { "\($0.kind.rawValue):\($0.name)" }.joined(separator: ","), privacy: .public)")
        case "snap":
            if NSApp.isHidden { NSApp.unhide(nil) }
            try? await Task.sleep(for: .milliseconds(800))
            writeSnapshots(to: arg)
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int(arg) ?? 1000))
        default:
            log.error("debug: p18 unknown step \(name, privacy: .public)")
        }
    }

    @MainActor private static func p18Idle(_ speech: SpeechModel) async {
        for _ in 0..<80 where speech.isActive { try? await Task.sleep(for: .milliseconds(100)) }
        log.info("debug: p18 idle=\(!speech.isActive)")
    }

    @MainActor private static func p18WaitRun(_ model: AppModel, _ threadId: String) async {
        for _ in 0..<1200 where model.isThreadBusy(threadId) { try? await Task.sleep(for: .milliseconds(250)) }
        let messages = (try? model.database?.messages(threadId: threadId)) ?? []
        for message in messages.suffix(2) {
            log.info("debug: p18 message \(message.role.rawValue, privacy: .public) files=\((message.meta.attachments ?? []).joined(separator: ","), privacy: .public) text=\(message.content.prefix(400), privacy: .public)")
        }
    }
}

extension SpeechModel {
    func debugText(_ key: String) -> String? { debugTarget(key)?.text() }

    func debugSetText(_ key: String, _ value: String) { debugTarget(key)?.setText(value) }
}
#endif
