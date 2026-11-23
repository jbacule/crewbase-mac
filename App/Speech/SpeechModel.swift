import AppKit
import CrewbaseCore
import CrewbaseSpeech
import CrewbaseWhisper
import Observation
import OSLog

/// A composer that takes dictation: its text, and how to send it.
@MainActor
struct DictationTarget {
    var key: String
    /// Who the composer writes to ("Dev", "#general"), for the Dynamic Island.
    var name: String
    var token: UUID
    var text: () -> String
    var setText: (String) -> Void
    /// Sends the composer's text as Return would.
    var send: () -> Void
}

/// Speech to text in the composers (PRD 7.21): the mic button, push to talk and the global voice shortcut.
/// Words go into the composer live and stay editable; nothing is sent until the person sends (or
/// releases push to talk with Send on Release on). Recognition is on-device only.
@MainActor
@Observable
final class SpeechModel {
    enum Phase: Equatable {
        case idle
        /// Asking for permission or loading the model.
        case starting
        case listening
        /// Stopped; the last words are coming in.
        case finishing
    }

    struct Failure: Equatable {
        var key: String
        var message: String
        /// A permission is off: offer Open System Settings.
        var permission: Bool
    }

    private(set) var phase: Phase = .idle
    /// The composer being dictated into.
    private(set) var activeKey: String?
    /// 0…1, for the level meter.
    private(set) var level: Float = 0
    private(set) var failure: Failure?
    private(set) var settings = SpeechSettings()
    private(set) var microphone: PermissionState = SpeechPermissions.microphone
    private(set) var speechPermission: PermissionState = SpeechPermissions.speech
    private(set) var modelStatus: SpeechModelStatus?
    private(set) var locales: [Locale] = []
    /// The composer with the keyboard focus, else the last one that had it.
    var focusedKey: String?
    @ObservationIgnored private(set) var lastFocusedKey: String?
    /// True while a shortcut field records, so push to talk doesn't take the keys.
    @ObservationIgnored var recordingShortcut = false

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private var targets: [String: DictationTarget] = [:]
    @ObservationIgnored private let dictation = LiveDictation()
    @ObservationIgnored private var text: DictationText?
    @ObservationIgnored private var pushToTalk = PushToTalk()
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var engineQueue: Task<Void, Never>?
    /// Bumped by every start and cancel; work for an older session is dropped.
    @ObservationIgnored private var session = 0
    /// The session the running engine belongs to; its words and levels count only while it's current.
    @ObservationIgnored private var engineSession = -1
    @ObservationIgnored private let log = Logger(subsystem: "app.crewbase.mac", category: "speech")
    /// Whisper models on this Mac (shared with the run queue's attachment transcription).
    @ObservationIgnored private(set) var whisper: WhisperEngine?
    /// Downloaded Whisper models, by id.
    private(set) var installedWhisper: Set<String> = []
    /// The Whisper model downloading, and how far (0…1).
    private(set) var downloading: (id: String, progress: Double)?
    private(set) var whisperError: String?
    /// Read Replies Aloud.
    let reader = ReadAloud()
    @ObservationIgnored private var silence: SilenceTimer?
    @ObservationIgnored private var silenceCheck: Timer?
    /// Composers whose text was dictated since their last send.
    @ObservationIgnored private var dictatedKeys: Set<String> = []
    /// Agents whose next reply is read aloud (their message was dictated).
    @ObservationIgnored private var voiceAgents: Set<String> = []
    #if DEBUG
    /// `-debugSpeechFile <path>`: dictation plays this file instead of using the microphone.
    @ObservationIgnored var debugSource: URL? = UserDefaults.standard.string(forKey: "debugSpeechFile").map { URL(fileURLWithPath: $0) }
    #endif

    init(model: AppModel) {
        self.model = model
        dictation.onUpdate = { [weak self] update in self?.received(update) }
        dictation.onLevel = { [weak self] level in
            guard let self, self.phase == .listening, self.engineSession == self.session else { return }
            self.level = level
            self.silence?.level(level)
        }
        dictation.onEnd = { [weak self] error in self?.endedByItself(error) }
    }

    var isActive: Bool { phase != .idle }
    var isListening: Bool { phase == .listening }

    func isActive(_ key: String) -> Bool { isActive && activeKey == key }

    /// The name of the composer being dictated into.
    var activeName: String? { activeKey.flatMap { targets[$0]?.name } }

    // MARK: Settings

    func load(_ db: AppDatabase, whisper: WhisperEngine) {
        settings = (try? db.setting(SpeechSettings.key, as: SpeechSettings.self)).flatMap { $0 } ?? SpeechSettings()
        self.whisper = whisper
        refreshWhisper()
        applyLocale()
        installMonitor()
    }

    var isEnabled: Bool { settings.enabled }

    /// Speech to Text off: stops anything listening.
    func setEnabled(_ on: Bool) {
        if !on { cancel() }
        update { $0.enabled = on }
    }

    // MARK: Whisper models

    func refreshWhisper() {
        guard let whisper else { return }
        installedWhisper = Set(WhisperModel.all.filter { whisper.isInstalled($0) }.map(\.id))
    }

    func isInstalled(_ model: WhisperModel) -> Bool { installedWhisper.contains(model.id) }

    /// Whisper is picked but its model isn't on this Mac yet.
    var whisperMissing: Bool { settings.engine == .whisper && !isInstalled(settings.model) }

    func download(_ whisperModel: WhisperModel) {
        guard let whisper, downloading == nil else { return }
        downloading = (whisperModel.id, 0)
        whisperError = nil
        log.info("Whisper download \(whisperModel.id, privacy: .public)")
        Task { [weak self] in
            do {
                try await whisper.download(whisperModel) { value in
                    Task { @MainActor in
                        guard let self, self.downloading?.id == whisperModel.id else { return }
                        self.downloading = (whisperModel.id, value)
                    }
                }
                self?.update { $0.whisperModel = whisperModel.id }
            } catch {
                self?.whisperError = String(localized: "\(whisperModel.name) couldn't be downloaded: \(error.localizedDescription)")
                self?.log.error("Whisper download failed: \(error.localizedDescription, privacy: .public)")
            }
            self?.downloading = nil
            self?.refreshWhisper()
        }
    }

    func delete(_ whisperModel: WhisperModel) {
        guard let whisper else { return }
        Task { [weak self] in
            try? await whisper.delete(whisperModel)
            self?.refreshWhisper()
        }
    }

    func installedSize(_ whisperModel: WhisperModel) -> Int64 { whisper?.installedSize(whisperModel) ?? 0 }

    func update(_ change: (inout SpeechSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        let localeChanged = next.localeIdentifier != settings.localeIdentifier
        settings = next
        model.setSetting(SpeechSettings.key, next)
        if localeChanged {
            applyLocale()
            Task { await refreshModelStatus() }
        }
    }

    private func applyLocale() {
        let id = settings.localeIdentifier
        if let queue = model.queue { Task { await queue.setSpeechLocale(id) } }
    }

    var locale: Locale { SpeechModels.locale(settings.localeIdentifier) }

    /// Permissions, languages and model status, for Settings › This Computer › Voice.
    func refreshStatus() async {
        refreshPermissions()
        if locales.isEmpty { locales = await SpeechModels.supportedLocales() }
        await refreshModelStatus()
    }

    func refreshPermissions() {
        microphone = SpeechPermissions.microphone
        speechPermission = SpeechPermissions.speech
    }

    func refreshModelStatus() async {
        modelStatus = await SpeechModels.status(for: locale)
    }

    func downloadModel() async {
        modelStatus = .downloading
        do {
            try await SpeechModels.download(for: locale)
        } catch {
            log.error("Speech model download failed: \(error.localizedDescription, privacy: .public)")
        }
        await refreshModelStatus()
    }

    /// Settings' Allow button: shows the system prompts.
    func requestPermissions() async {
        if SpeechPermissions.microphone == .notDetermined { _ = await SpeechPermissions.requestMicrophone() }
        if SpeechPermissions.speech == .notDetermined { _ = await SpeechPermissions.requestSpeech() }
        refreshPermissions()
    }

    enum PrivacyPane: String {
        case microphone = "Privacy_Microphone"
        case speech = "Privacy_SpeechRecognition"
    }

    func openSystemSettings(_ pane: PrivacyPane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Composers

    func register(_ target: DictationTarget) {
        targets[target.key] = target
    }

    func unregister(key: String, token: UUID) {
        guard targets[key]?.token == token else { return }
        if activeKey == key { cancel() }
        targets[key] = nil
    }

    func focusChanged(key: String, focused: Bool) {
        if focused {
            focusedKey = key
            lastFocusedKey = key
        } else if focusedKey == key {
            focusedKey = nil
        }
    }

    /// The mic button: start, or stop when this composer is listening.
    func toggle(_ key: String) {
        if isActive(key) { stop() } else { start(key) }
    }

    func start(_ key: String) {
        if isActive {
            if activeKey == key { return }
            cancel()
        }
        guard settings.enabled, let target = targets[key] else { return }
        if whisperMissing {
            failure = Failure(key: key, message: String(localized: "Download the Whisper \(settings.model.name) model in Settings › This Computer › Voice, or pick Apple as the engine."),
                              permission: false)
            return
        }
        reader.stop()
        session += 1
        let current = session
        failure = nil
        activeKey = key
        phase = .starting
        var dictated = DictationText(original: target.text())
        dictated.removesFillers = settings.removeFillerWords
        text = dictated
        var source = LiveDictation.Source.microphone
        #if DEBUG
        if let debugSource { source = .file(debugSource) }
        #endif
        let localeId = settings.localeIdentifier
        var options = LiveDictation.Options(vocabulary: settings.vocabulary, inputDeviceID: settings.inputDeviceID)
        if settings.engine == .whisper, let whisper {
            options.recognizer = WhisperLiveRecognizer(
                engine: whisper,
                options: WhisperOptions(model: settings.model, localeIdentifier: localeId,
                                        translate: settings.translateToEnglish, vocabulary: settings.vocabulary))
        }
        log.info("Dictation start key=\(key, privacy: .public) engine=\(self.settings.engine.rawValue, privacy: .public)")
        enqueue { [weak self] in
            guard let self, self.session == current else { return }
            self.engineSession = current
            do {
                try await self.dictation.start(localeIdentifier: localeId, source: source, options: options)
                // Cancelled while starting: the cancel queued behind this stops the engine.
                if self.session == current, self.phase == .starting { self.beganListening() }
            } catch {
                if self.session == current { self.failed(key: key, error) }
            }
            self.refreshPermissions()
        }
    }

    /// Stops listening and keeps the words; with `send`, sends them as Return would.
    func stop(send: Bool = false) {
        guard let key = activeKey else { return }
        switch phase {
        case .idle, .finishing:
            return
        case .starting:
            // Nothing heard yet.
            cancel()
            return
        case .listening:
            break
        }
        phase = .finishing
        let current = session
        enqueue { [weak self] in
            guard let self else { return }
            await self.dictation.stop()
            guard self.session == current, self.activeKey == key else { return }
            self.text?.finish()
            if let text = self.text { self.targets[key]?.setText(text.composed) }
            let heard = self.text?.heardAnything ?? false
            if heard { self.dictatedKeys.insert(key) }
            self.reset()
            self.playSound(start: false)
            self.log.info("Dictation stop key=\(key, privacy: .public) send=\(send && heard)")
            if send, heard { self.targets[key]?.send() }
        }
    }

    /// Esc: stops and puts back the text from before dictation.
    func cancel() {
        guard isActive, let key = activeKey else { return }
        session += 1
        dictatedKeys.remove(key)
        if let original = text?.original { targets[key]?.setText(original) }
        reset()
        pushToTalk.reset()
        log.info("Dictation cancel key=\(key, privacy: .public)")
        enqueue { [weak self] in await self?.dictation.cancel() }
    }

    /// Runs engine starts, stops and cancels one after another, so a quick cancel and start (or a stop
    /// still finishing) never overlap.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = engineQueue
        engineQueue = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    /// The person typed in the composer while it listens.
    func composerEdited(_ key: String, text value: String) {
        guard isActive(key) else { return }
        text?.composerChanged(to: value)
    }

    private func received(_ update: TranscriptUpdate) {
        guard engineSession == session, let key = activeKey, var text else { return }
        if phase == .starting { beganListening() }
        if !update.text.isEmpty { silence?.words() }
        text.apply(update)
        self.text = text
        targets[key]?.setText(text.composed)
    }

    private func endedByItself(_ error: Error?) {
        guard engineSession == session, let key = activeKey, phase == .listening || phase == .starting else { return }
        text?.finish()
        if let text { targets[key]?.setText(text.composed) }
        reset()
        pushToTalk.reset()
        if let error { failed(key: key, error) }
    }

    private func failed(key: String, _ error: Error) {
        guard !(error is CancellationError) else { return }
        log.error("Dictation failed: \(error.localizedDescription, privacy: .public)")
        if activeKey == key {
            if let original = text?.original { targets[key]?.setText(original) }
            reset()
        }
        pushToTalk.reset()
        let permission = (error as? SpeechError) == .microphoneDenied || (error as? SpeechError) == .speechDenied
        failure = Failure(key: key, message: error.localizedDescription, permission: permission)
        refreshPermissions()
    }

    func dismissFailure() { failure = nil }

    private func beganListening() {
        phase = .listening
        playSound(start: true)
        // Starting Apple Speech downloads its model when it's missing, so the Voice page's status is stale.
        if settings.engine == .apple, modelStatus != .installed {
            Task { await refreshModelStatus() }
        }
        silence = settings.autoStopSeconds > 0 ? SilenceTimer(seconds: settings.autoStopSeconds) : nil
        silenceCheck?.invalidate()
        guard silence != nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkSilence() }
        }
        RunLoop.main.add(timer, forMode: .common)
        silenceCheck = timer
    }

    /// Auto Stop: nothing heard for the set time. Push to talk keeps listening while the key is held.
    private func checkSilence() {
        guard phase == .listening, let silence, !pushToTalk.isHolding, silence.shouldStop() else { return }
        log.info("Dictation auto-stop after \(silence.seconds)s of silence")
        stop()
    }

    private func playSound(start: Bool) {
        guard settings.sounds else { return }
        NSSound(named: start ? "Tink" : "Pop")?.play()
    }

    /// A composer sent its text: when it was dictated, the agent's reply may be read aloud.
    func composerSent(_ key: String) {
        guard dictatedKeys.remove(key) != nil else { return }
        let agentId: String? = key == DictationKeys.dock ? model.dock?.agentId
            : key.hasPrefix("chat:") ? String(key.dropFirst(5)) : nil
        if let agentId, model.agent(id: agentId) != nil { voiceAgents.insert(agentId) }
    }

    /// A run finished: reads the reply aloud when its message was dictated and the setting is on.
    func replyFinished(agentId: String, text: String) {
        guard voiceAgents.remove(agentId) != nil, settings.readAloud.enabled, settings.readAloud.afterDictation,
              !isActive else { return }
        reader.speak(text, id: agentId, settings: settings.readAloud, localeIdentifier: settings.localeIdentifier)
    }

    private func reset() {
        silenceCheck?.invalidate()
        silenceCheck = nil
        silence = nil
        phase = .idle
        activeKey = nil
        text = nil
        level = 0
    }

    // MARK: Push to talk

    /// ⌥Space (or the recorded shortcut) while Crewbase is in front: hold to dictate into the focused
    /// composer, release to stop.
    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handlePushToTalk(self?.pushToTalk.interrupted() ?? .none, key: nil) }
        }
    }

    /// Returns true when the event was push to talk's.
    private func handle(_ event: NSEvent) -> Bool {
        guard settings.enabled, let spec = settings.pushToTalk, !recordingShortcut else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.type {
        case .keyDown:
            if pushToTalk.isHolding {
                if event.keyCode == 53 {
                    handlePushToTalk(pushToTalk.escape(), key: nil)
                    return true
                }
                return UInt32(event.keyCode) == spec.keyCode
            }
            guard PushToTalk.matches(spec, keyCode: event.keyCode, command: flags.contains(.command),
                                     option: flags.contains(.option), control: flags.contains(.control),
                                     shift: flags.contains(.shift)) else { return false }
            guard let key = pushToTalkTarget() else { return false }
            handlePushToTalk(pushToTalk.pressed(isRepeat: event.isARepeat), key: key)
            return true
        case .keyUp:
            guard pushToTalk.isHolding, UInt32(event.keyCode) == spec.keyCode else { return false }
            release()
            return true
        case .flagsChanged:
            guard pushToTalk.isHolding,
                  PushToTalk.modifiersReleased(spec, command: flags.contains(.command), option: flags.contains(.option),
                                               control: flags.contains(.control), shift: flags.contains(.shift))
            else { return false }
            release()
            return false
        default:
            return false
        }
    }

    private func release() {
        handlePushToTalk(pushToTalk.released(sendOnRelease: settings.sendOnRelease,
                                             heardAnything: text?.heardAnything ?? false), key: nil)
    }

    /// The composer push to talk dictates into: the focused one, else the key window's.
    private func pushToTalkTarget() -> String? {
        if let focusedKey, targets[focusedKey] != nil { return focusedKey }
        if NSApp.keyWindow === model.dock?.panelWindow, targets[DictationKeys.dock] != nil { return DictationKeys.dock }
        if let lastFocusedKey, targets[lastFocusedKey] != nil { return lastFocusedKey }
        // Nothing focused yet: the open agent's chat.
        if let agentId = model.selectedAgentId, targets[DictationKeys.chat(agentId)] != nil {
            return DictationKeys.chat(agentId)
        }
        return nil
    }

    private func handlePushToTalk(_ action: PushToTalk.Action, key: String?) {
        switch action {
        case .none: break
        case .start: if let key { start(key) }
        case .stop(let send): stop(send: send)
        case .cancel: cancel()
        }
    }

    #if DEBUG
    func debugTarget(_ key: String) -> DictationTarget? { targets[key] }

    /// Push to talk without key events: down starts on the push-to-talk target, up releases.
    func debugPushToTalk(down: Bool) {
        if down {
            handlePushToTalk(pushToTalk.pressed(isRepeat: false), key: pushToTalkTarget())
        } else {
            release()
        }
    }
    #endif

    // MARK: Voice from anywhere

    /// The global voice shortcut: opens the dock's quick chat on the last agent and starts dictating.
    func dictateFromAnywhere() {
        guard settings.enabled else { return }
        let agentId = model.dock?.agentId ?? model.selectedAgentId ?? model.dockAgents.first?.id ?? model.agents.first?.id
        guard let agentId else { return }
        if isActive { cancel() }
        model.dock?.open(agentId: agentId)
        Task { [weak self] in
            // The dock's composer registers once it's on screen.
            for _ in 0..<20 {
                if self?.targets[DictationKeys.dock] != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            self?.start(DictationKeys.dock)
        }
    }
}

/// Composer keys for dictation.
enum DictationKeys {
    static let dock = "dock"

    static func chat(_ id: String) -> String { "chat:\(id)" }
}
