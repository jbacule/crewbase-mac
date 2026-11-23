import AVFoundation
import CrewbaseCore
import CrewbaseSpeech
import Observation

/// Read Replies Aloud (PRD 7.21): an agent's reply spoken with an Apple voice, on this Mac.
@MainActor
@Observable
final class ReadAloud {
    /// What's being read (a message or agent id), for the Stop Reading action.
    private(set) var speakingId: String?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let delegate = ReadAloudDelegate()

    init() {
        synthesizer.delegate = delegate
        delegate.onFinish = { [weak self] in self?.speakingId = nil }
    }

    func speak(_ markdown: String, id: String, settings: ReadAloudSettings, localeIdentifier: String?) {
        let text = SpokenText.from(markdown: markdown)
        guard !text.isEmpty else { return }
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = Float(settings.rate)
        if let id = settings.voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: id) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: SpeechModels.locale(localeIdentifier).identifier(.bcp47))
        }
        speakingId = id
        synthesizer.speak(utterance)
    }

    func stop() {
        guard synthesizer.isSpeaking || speakingId != nil else { return }
        synthesizer.stopSpeaking(at: .immediate)
        speakingId = nil
    }

    /// Voices for the picker: the better ones first, then by name.
    static func voices(localeIdentifier: String?) -> [AVSpeechSynthesisVoice] {
        let language = SpeechModels.locale(localeIdentifier).language.languageCode?.identifier ?? "en"
        let all = AVSpeechSynthesisVoice.speechVoices()
        let matching = all.filter { $0.language.hasPrefix(language) }
        return (matching.isEmpty ? all : matching).sorted {
            $0.quality.rawValue != $1.quality.rawValue ? $0.quality.rawValue > $1.quality.rawValue : $0.name < $1.name
        }
    }

    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: String(localized: "\(voice.name) (Premium)")
        case .enhanced: String(localized: "\(voice.name) (Enhanced)")
        default: voice.name
        }
    }
}

/// AVSpeechSynthesizer calls back on its own queue.
private final class ReadAloudDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    // Set once at init, before any speech starts.
    var onFinish: (@MainActor () -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finish = onFinish
        Task { @MainActor in finish?() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let finish = onFinish
        Task { @MainActor in finish?() }
    }
}
