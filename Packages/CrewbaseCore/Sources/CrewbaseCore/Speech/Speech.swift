import CrewbaseSpeech
import CrewbaseWhisper
import Foundation

/// Settings › This Computer › Voice (PRD 7.21), stored as one JSON value under `SpeechSettings.key`.
public struct SpeechSettings: Codable, Sendable, Equatable {
    public static let key = "speech"
    /// ⌥Space.
    public static let defaultPushToTalk = HotKeySpec(keyCode: HotKeySpec.spaceKeyCode, key: "Space", option: true)
    /// Auto Stop choices, in seconds; 0 is off.
    public static let autoStopChoices: [Double] = [0, 2, 3, 5, 10]

    /// Speech to Text on or off: the mic buttons, push to talk, the voice shortcut, audio attachments and
    /// `transcribe_file`.
    public var enabled: Bool
    public var engine: SpeechEngine
    /// The Whisper model's id (`WhisperModel.id`), used when `engine` is Whisper.
    public var whisperModel: String
    /// A locale identifier ("en-US"); nil is the system language.
    public var localeIdentifier: String?
    /// Whisper only: speak any language, get English text.
    public var translateToEnglish: Bool
    /// Push to talk sends as soon as the shortcut is released.
    public var sendOnRelease: Bool
    /// Hold to dictate while Crewbase is in front; nil turns push to talk off.
    public var pushToTalk: HotKeySpec?
    /// Stop after this many seconds of silence; 0 is off.
    public var autoStopSeconds: Double
    /// A sound when dictation starts and stops.
    public var sounds: Bool
    public var removeFillerWords: Bool
    /// Names and terms to expect.
    public var vocabulary: [String]
    /// A microphone's Core Audio UID; nil is the system default.
    public var inputDeviceID: String?
    public var readAloud: ReadAloudSettings

    public init(enabled: Bool = true, engine: SpeechEngine = .apple, whisperModel: String = WhisperModel.default.id,
                localeIdentifier: String? = nil, translateToEnglish: Bool = false, sendOnRelease: Bool = false,
                pushToTalk: HotKeySpec? = SpeechSettings.defaultPushToTalk, autoStopSeconds: Double = 0,
                sounds: Bool = true, removeFillerWords: Bool = false, vocabulary: [String] = [],
                inputDeviceID: String? = nil, readAloud: ReadAloudSettings = ReadAloudSettings()) {
        self.enabled = enabled
        self.engine = engine
        self.whisperModel = whisperModel
        self.localeIdentifier = localeIdentifier
        self.translateToEnglish = translateToEnglish
        self.sendOnRelease = sendOnRelease
        self.pushToTalk = pushToTalk
        self.autoStopSeconds = autoStopSeconds
        self.sounds = sounds
        self.removeFillerWords = removeFillerWords
        self.vocabulary = vocabulary
        self.inputDeviceID = inputDeviceID
        self.readAloud = readAloud
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SpeechSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        engine = (try? c.decodeIfPresent(SpeechEngine.self, forKey: .engine)) ?? defaults.engine
        whisperModel = try c.decodeIfPresent(String.self, forKey: .whisperModel) ?? defaults.whisperModel
        localeIdentifier = try c.decodeIfPresent(String.self, forKey: .localeIdentifier)
        translateToEnglish = try c.decodeIfPresent(Bool.self, forKey: .translateToEnglish) ?? false
        sendOnRelease = try c.decodeIfPresent(Bool.self, forKey: .sendOnRelease) ?? false
        // Missing is the default; an explicit null is "off".
        pushToTalk = c.contains(.pushToTalk) ? try c.decodeIfPresent(HotKeySpec.self, forKey: .pushToTalk)
            : Self.defaultPushToTalk
        autoStopSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .autoStopSeconds) ?? 0)
        sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? true
        removeFillerWords = try c.decodeIfPresent(Bool.self, forKey: .removeFillerWords) ?? false
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? []
        inputDeviceID = try c.decodeIfPresent(String.self, forKey: .inputDeviceID)
        readAloud = (try? c.decodeIfPresent(ReadAloudSettings.self, forKey: .readAloud)) ?? ReadAloudSettings()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(engine, forKey: .engine)
        try c.encode(whisperModel, forKey: .whisperModel)
        try c.encodeIfPresent(localeIdentifier, forKey: .localeIdentifier)
        try c.encode(translateToEnglish, forKey: .translateToEnglish)
        try c.encode(sendOnRelease, forKey: .sendOnRelease)
        try c.encode(pushToTalk, forKey: .pushToTalk)
        try c.encode(autoStopSeconds, forKey: .autoStopSeconds)
        try c.encode(sounds, forKey: .sounds)
        try c.encode(removeFillerWords, forKey: .removeFillerWords)
        try c.encode(vocabulary, forKey: .vocabulary)
        try c.encodeIfPresent(inputDeviceID, forKey: .inputDeviceID)
        try c.encode(readAloud, forKey: .readAloud)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, engine, whisperModel, localeIdentifier, translateToEnglish, sendOnRelease, pushToTalk
        case autoStopSeconds, sounds, removeFillerWords, vocabulary, inputDeviceID, readAloud
    }

    public var model: WhisperModel { WhisperModel.named(whisperModel) }

    /// Vocabulary typed as one comma- or line-separated list.
    public static func parseVocabulary(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Where Whisper models are kept.
    public static func modelsDir(_ paths: AppPaths) -> URL {
        paths.supportDir.appendingPathComponent("Speech Models", isDirectory: true)
    }
}

/// Read Replies Aloud (text to speech with Apple's voices).
public struct ReadAloudSettings: Codable, Sendable, Equatable {
    public static let rateRange: ClosedRange<Double> = 0.3...0.7

    public var enabled: Bool
    /// An `AVSpeechSynthesisVoice` identifier; nil is the system voice for the language.
    public var voiceIdentifier: String?
    /// 0.5 is the normal speaking rate.
    public var rate: Double
    /// Read the reply aloud after a message you dictated.
    public var afterDictation: Bool

    public init(enabled: Bool = false, voiceIdentifier: String? = nil, rate: Double = 0.5, afterDictation: Bool = true) {
        self.enabled = enabled
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
        self.afterDictation = afterDictation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        voiceIdentifier = try c.decodeIfPresent(String.self, forKey: .voiceIdentifier)
        let raw = try c.decodeIfPresent(Double.self, forKey: .rate) ?? 0.5
        rate = min(max(raw, Self.rateRange.lowerBound), Self.rateRange.upperBound)
        afterDictation = try c.decodeIfPresent(Bool.self, forKey: .afterDictation) ?? true
    }

    private enum CodingKeys: String, CodingKey { case enabled, voiceIdentifier, rate, afterDictation }
}

/// Transcribes with whatever Settings › This Computer › Voice says at the time: off, Apple, or the
/// downloaded Whisper model. Used for audio attachments and `transcribe_file`.
public struct SettingsTranscriber: FileTranscriber {
    public let database: AppDatabase
    public let whisper: WhisperEngine

    public init(database: AppDatabase, whisper: WhisperEngine? = nil) {
        self.database = database
        self.whisper = whisper ?? WhisperEngine(modelsDir: SpeechSettings.modelsDir(database.paths))
    }

    public var settings: SpeechSettings {
        (try? database.setting(SpeechSettings.key, as: SpeechSettings.self)).flatMap { $0 } ?? SpeechSettings()
    }

    public var isEnabled: Bool { settings.enabled }

    public func transcribe(_ url: URL, localeIdentifier: String?) async throws -> String {
        let settings = settings
        let locale = localeIdentifier ?? settings.localeIdentifier
        if settings.engine == .whisper, whisper.isInstalled(settings.model) {
            let options = WhisperOptions(model: settings.model, localeIdentifier: locale,
                                         translate: settings.translateToEnglish, vocabulary: settings.vocabulary)
            return try await WhisperFileTranscriber(engine: whisper, options: options).transcribe(url, localeIdentifier: nil)
        }
        return try await AppleFileTranscriber().transcribe(url, localeIdentifier: locale)
    }
}

/// Push to talk (PRD 7.21): hold the shortcut to dictate, release to stop. A tap too short to say
/// anything cancels; Send on Release sends what was heard.
public struct PushToTalk: Sendable, Equatable {
    /// Shorter holds are taps and cancel.
    public static let minimumHold: TimeInterval = 0.3

    public enum Action: Sendable, Equatable {
        case none
        case start
        case stop(send: Bool)
        case cancel
    }

    public private(set) var holdingSince: Date?

    public init() {}

    public var isHolding: Bool { holdingSince != nil }

    /// The shortcut went down. Key repeats while holding do nothing.
    public mutating func pressed(isRepeat: Bool, at date: Date = Date()) -> Action {
        guard holdingSince == nil, !isRepeat else { return .none }
        holdingSince = date
        return .start
    }

    /// The key or one of its modifiers came up.
    public mutating func released(at date: Date = Date(), sendOnRelease: Bool, heardAnything: Bool) -> Action {
        guard let since = holdingSince else { return .none }
        holdingSince = nil
        if date.timeIntervalSince(since) < Self.minimumHold, !heardAnything { return .cancel }
        return .stop(send: sendOnRelease && heardAnything)
    }

    /// Esc while holding.
    public mutating func escape() -> Action {
        guard holdingSince != nil else { return .none }
        holdingSince = nil
        return .cancel
    }

    /// Crewbase went to the background while holding: stop, never send.
    public mutating func interrupted() -> Action {
        guard holdingSince != nil else { return .none }
        holdingSince = nil
        return .stop(send: false)
    }

    /// Dictation ended by itself (an error) while holding.
    public mutating func reset() { holdingSince = nil }

    /// A key-down event is the shortcut: same key and exactly its modifiers.
    public static func matches(_ spec: HotKeySpec, keyCode: UInt16, command: Bool, option: Bool, control: Bool,
                               shift: Bool) -> Bool {
        UInt32(keyCode) == spec.keyCode && spec.command == command && spec.option == option
            && spec.control == control && spec.shift == shift
    }

    /// A modifier change ends the hold when one the shortcut needs is no longer down.
    public static func modifiersReleased(_ spec: HotKeySpec, command: Bool, option: Bool, control: Bool,
                                         shift: Bool) -> Bool {
        (spec.command && !command) || (spec.option && !option) || (spec.control && !control) || (spec.shift && !shift)
    }
}

/// Audio and video attached to a message reach the agent as text (PRD 7.21): each file is transcribed on
/// this Mac and its transcript added to the prompt; the file stays attached.
public enum AudioTranscripts {
    public static func note(_ attachments: [String], workspace: String, transcriber: any FileTranscriber,
                            localeIdentifier: String?) async -> String {
        let audio = attachments.filter(AudioFiles.isTranscribable)
        guard !audio.isEmpty, transcriber.isEnabled else { return "" }
        var parts: [String] = []
        for path in audio {
            let url = URL(fileURLWithPath: path.hasPrefix("/") ? path : "\(workspace)/\(path)")
            do {
                let text = try await transcriber.transcribe(url, localeIdentifier: localeIdentifier)
                parts.append("\(path):\n\(text.isEmpty ? "(no speech)" : text)")
            } catch {
                parts.append("\(path):\n(couldn't be transcribed: \(error.localizedDescription))")
            }
        }
        return "\n\nTranscripts of the attached audio (transcribed on this Mac):\n\n" + parts.joined(separator: "\n\n")
    }
}

/// `transcribe_file` (PRD 7.21): an agent turns an audio or video file in its folders into text, on this
/// Mac. Files only from its workspace, its project folder or `~/Crewbase/Shared`.
public struct TranscribeTools: Sendable {
    public let database: AppDatabase
    public let agentId: String
    public let transcriber: any FileTranscriber

    public static let maxFileSize: Int64 = 2 * 1024 * 1024 * 1024

    public init(database: AppDatabase, agentId: String, transcriber: (any FileTranscriber)? = nil) {
        self.database = database
        self.agentId = agentId
        self.transcriber = transcriber ?? SettingsTranscriber(database: database)
    }

    public static let transcribeFile = ToolSpec(
        name: "transcribe_file",
        description: "Transcribe an audio or video file (m4a, mp3, wav, aiff, caf, mov, mp4) into text, on this Mac with Apple's on-device speech recognition. The file must be in your workspace, your project folder or the shared folder; give its path (absolute, or relative to your workspace).",
        parameters: [("path", "The audio or video file's path.")],
        optional: [("language", "A language code such as en-US or fr-FR; by default the language set in Crewbase.")])

    public static let all = [transcribeFile]

    public static func handles(_ name: String) -> Bool { all.contains { $0.name == name } }

    /// Nothing while Speech to Text is off.
    public func tools() -> [ToolSpec] { transcriber.isEnabled ? Self.all : [] }

    public func call(_ name: String, arguments: [String: String]) async -> ToolReply {
        guard name == Self.transcribeFile.name else { return ToolReply("Unknown tool: \(name)", isError: true) }
        guard transcriber.isEnabled else {
            return ToolReply("Speech to Text is turned off in Crewbase (Settings › This Computer › Voice).", isError: true)
        }
        do {
            return try await transcribe(arguments["path"] ?? "", language: arguments["language"])
        } catch {
            return ToolReply("Error: \(error.localizedDescription)", isError: true)
        }
    }

    func transcribe(_ raw: String, language: String?) async throws -> ToolReply {
        guard let agent = try database.agent(id: agentId) else { return ToolReply("Agent not found.", isError: true) }
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return ToolReply("Give the file's path.", isError: true) }
        if path.hasPrefix("file://"), let url = URL(string: path) { path = url.path }
        if path.hasPrefix("~/") { path = NSHomeDirectory() + String(path.dropFirst(1)) }
        if !path.hasPrefix("/") { path = agent.workspaceDir + "/" + path }
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let roots = [agent.workspaceDir, agent.projectPath, database.paths.sharedDir.path].compactMap { $0 }
        guard ImagePolicy.isInside(resolved.path, roots: roots) else {
            return ToolReply("Only files in your workspace, your project folder or the shared folder can be transcribed.",
                             isError: true)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue else {
            return ToolReply("No file at \(resolved.path).", isError: true)
        }
        guard AudioFiles.isTranscribable(resolved.path) else {
            return ToolReply("\(resolved.lastPathComponent) isn't an audio or video file Crewbase can transcribe.", isError: true)
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: resolved.path)[.size]) as? NSNumber)?.int64Value ?? 0
        guard size <= Self.maxFileSize else { return ToolReply("That file is too large to transcribe.", isError: true) }
        let saved = (try? database.setting(SpeechSettings.key, as: SpeechSettings.self))??.localeIdentifier
        let locale = language.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? saved
        let text = try await transcriber.transcribe(resolved, localeIdentifier: locale)
        return ToolReply(text.isEmpty ? "No speech was found in \(resolved.lastPathComponent)." : text)
    }
}
