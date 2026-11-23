import AVFoundation
import Foundation
#if os(macOS)
import CoreAudio
#endif

/// Which recognizer turns speech into text (Settings › This Computer › Voice).
public enum SpeechEngine: String, Codable, Sendable, CaseIterable {
    /// Apple's Speech framework, on-device. Built in.
    case apple
    /// OpenAI Whisper through WhisperKit (Core ML), with a downloaded model.
    case whisper
}

/// The Whisper models Crewbase offers, from `argmaxinc/whisperkit-coreml` on Hugging Face.
public struct WhisperModel: Sendable, Hashable, Identifiable {
    /// The WhisperKit variant ("openai_whisper-base").
    public var id: String
    public var name: String
    /// About this much to download.
    public var megabytes: Int
    public var detail: String

    public static let all: [WhisperModel] = [
        WhisperModel(id: "openai_whisper-tiny", name: "Tiny", megabytes: 75,
                     detail: String(localized: "Fastest, least accurate.")),
        WhisperModel(id: "openai_whisper-base", name: "Base", megabytes: 145,
                     detail: String(localized: "Fast, good for short messages.")),
        WhisperModel(id: "openai_whisper-small", name: "Small", megabytes: 480,
                     detail: String(localized: "More accurate, a little slower.")),
        WhisperModel(id: "openai_whisper-large-v3-v20240930_turbo_632MB", name: "Large v3 Turbo", megabytes: 632,
                     detail: String(localized: "Most accurate. Best on Apple silicon with 16 GB or more.")),
    ]

    public static let `default` = all[1]

    public static func named(_ id: String?) -> WhisperModel {
        all.first { $0.id == id } ?? .default
    }
}

/// Spoken fillers ("um", "uh") taken out of dictation when Remove Filler Words is on.
public enum FillerWords {
    public static let words: Set<String> = ["um", "umm", "uh", "uhh", "uh-huh", "erm", "er", "ah", "hmm", "mm", "mhm"]

    public static func remove(_ text: String) -> String {
        var out: [Substring] = []
        for word in text.split(separator: " ") {
            let bare = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if words.contains(bare) {
                // Keep sentence punctuation that hung off the filler ("um." ends the sentence).
                if let last = word.last, ".?!".contains(last), let previous = out.popLast() {
                    let trimmed = previous.last.map { ",;".contains($0) } == true ? previous.dropLast() : previous
                    out.append(Substring(String(trimmed) + String(last)))
                }
                continue
            }
            out.append(word)
        }
        var result = out.joined(separator: " ")
        // "So, , I think" → "So, I think".
        while result.contains(", ,") { result = result.replacingOccurrences(of: ", ,", with: ",") }
        if result.hasPrefix(", ") { result.removeFirst(2) }
        if let first = result.first, first.isLowercase, let original = text.first, original.isUppercase {
            result = first.uppercased() + result.dropFirst()
        }
        return result
    }
}

/// Auto-stop after silence: dictation stops once nothing was heard for `seconds`.
public struct SilenceTimer: Sendable, Equatable {
    /// A meter level above this counts as speaking.
    public static let voiceLevel: Float = 0.2

    public var seconds: Double
    public private(set) var lastHeard: Date

    public init(seconds: Double, start: Date = Date()) {
        self.seconds = seconds
        self.lastHeard = start
    }

    public mutating func level(_ level: Float, at date: Date = Date()) {
        if level >= Self.voiceLevel { lastHeard = date }
    }

    /// New words count as speaking too (the meter can miss soft speech).
    public mutating func words(at date: Date = Date()) { lastHeard = date }

    public func shouldStop(at date: Date = Date()) -> Bool {
        seconds > 0 && date.timeIntervalSince(lastHeard) >= seconds
    }
}

/// An agent's reply as it should be read aloud: Markdown marks, code and links taken out.
public enum SpokenText {
    public static func from(markdown: String) -> String {
        var lines: [String] = []
        var inCode = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if !inCode { lines.append(String(localized: "(code)")) }
                inCode.toggle()
                continue
            }
            if inCode || line.isEmpty { continue }
            if line.hasPrefix("|") { continue }
            var text = line
            // Headings, quotes and list marks.
            while let first = text.first, "#>".contains(first) { text.removeFirst() }
            if text.hasPrefix("- ") || text.hasPrefix("* ") || text.hasPrefix("+ ") { text.removeFirst(2) }
            text = text.replacingOccurrences(of: #"!\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            text = text.replacingOccurrences(of: #"https?://\S+"#, with: String(localized: "a link"), options: .regularExpression)
            for mark in ["**", "__", "`", "~~"] { text = text.replacingOccurrences(of: mark, with: "") }
            text = text.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)([^*]+)\*"#, with: "$1", options: .regularExpression)
            text = text.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { lines.append(text) }
        }
        return lines.joined(separator: "\n")
    }
}

/// A microphone the person can pick.
public struct AudioInputDevice: Sendable, Hashable, Identifiable {
    /// The Core Audio device UID.
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The Mac's microphones, the system default first.
    public static func all() -> [AudioInputDevice] {
        #if os(macOS)
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                                       position: .unspecified)
        return session.devices.map { AudioInputDevice(id: $0.uniqueID, name: $0.localizedName) }
        #else
        return []
        #endif
    }

    #if os(macOS)
    /// The Core Audio device for a UID, or nil when it's not connected.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
    #endif
}

/// A recognizer fed with microphone buffers, for engines other than Apple's (Whisper).
public protocol BufferRecognizer: AnyObject, Sendable {
    /// The format buffers must be in (Whisper: 16 kHz mono Float32).
    var format: AVAudioFormat { get }
    func append(_ buffer: AVAudioPCMBuffer)
    func updates() -> AsyncThrowingStream<TranscriptUpdate, any Error>
    /// No more audio: emit the final text and end the updates.
    func finish() async
    func cancel() async
}
