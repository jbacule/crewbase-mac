import AVFoundation
import Foundation
import Speech

/// Turns an audio or video file into text. Tests use a stub; the apps use `AppleFileTranscriber`.
public protocol FileTranscriber: Sendable {
    /// `localeIdentifier` nil is the system language.
    func transcribe(_ url: URL, localeIdentifier: String?) async throws -> String
    /// False while Speech to Text is turned off: attachments stay plain files.
    var isEnabled: Bool { get }
}

extension FileTranscriber {
    public var isEnabled: Bool { true }
}

/// On-device file transcription with Apple's Speech framework (PRD 7.21). Nothing leaves the device.
public struct AppleFileTranscriber: FileTranscriber {
    public init() {}

    public func transcribe(_ url: URL, localeIdentifier: String?) async throws -> String {
        let name = url.lastPathComponent
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw SpeechError.unreadableFile(name) }
        let locale = try await SpeechModels.prepare(SpeechModels.locale(localeIdentifier))
        var source = url
        var temporary: URL?
        if AudioFiles.isVideo(url.path) {
            let extracted = try await Self.extractAudio(url)
            source = extracted
            temporary = extracted
        }
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        let text: String
        if #available(macOS 26, iOS 26, *) {
            text = try await Self.analyze(source, locale: locale, name: name)
        } else {
            text = try await Self.recognize(source, locale: locale)
        }
        return DictationText.clean(text)
    }

    @available(macOS 26, iOS 26, *)
    private static func analyze(_ url: URL, locale: Locale, name: String) async throws -> String {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw SpeechError.unreadableFile(name) }
        let recognizer = RecognizerModule.make(locale, longForm: true)
        let analyzer = SpeechAnalyzer(modules: [recognizer.module])
        let results = recognizer.results()
        let collector = Task {
            var text = ""
            for try await update in results where update.isFinal {
                text = DictationText.join(text, DictationText.clean(update.text))
            }
            return text
        }
        do {
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        } catch {
            collector.cancel()
            throw error
        }
        return try await collector.value
    }

    /// macOS 14 and 15: `SFSpeechRecognizer` with on-device recognition required.
    private static func recognize(_ url: URL, locale: Locale) async throws -> String {
        guard SpeechPermissions.speech == .granted else { throw SpeechError.speechDenied }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw SpeechError.onDeviceUnavailable(language: SpeechModels.displayName(locale))
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let box = RecognitionBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
                box.set(continuation, task: recognizer.recognitionTask(with: request, resultHandler: box.handler()))
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Copies a video's sound into a temporary m4a.
    static func extractAudio(_ url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw SpeechError.unreadableFile(url.lastPathComponent)
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-audio-\(UUID().uuidString).m4a")
        do {
            if #available(macOS 15, iOS 18, *) {
                try await session.export(to: out, as: .m4a)
            } else {
                session.outputURL = out
                session.outputFileType = .m4a
                await session.export()
                if let error = session.error { throw error }
            }
        } catch {
            throw SpeechError.unreadableFile(url.lastPathComponent)
        }
        return out
    }
}

/// Bridges an `SFSpeechRecognitionTask` callback to one continuation, resumed once.
final class RecognitionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, any Error>?
    private var task: SFSpeechRecognitionTask?

    func set(_ continuation: CheckedContinuation<String, any Error>, task: SFSpeechRecognitionTask) {
        lock.lock()
        self.continuation = continuation
        self.task = task
        lock.unlock()
    }

    private func finish(_ result: Result<String, any Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        let task = self.task
        lock.unlock()
        task?.cancel()
        finish(.failure(CancellationError()))
    }

    nonisolated func handler() -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { [self] result, error in
            if let result, result.isFinal {
                finish(.success(result.bestTranscription.formattedString))
            } else if let error {
                let code = (error as NSError).code
                // 1110: no speech was detected.
                finish(code == 1110 ? .success("") : .failure(SpeechError.failed(error.localizedDescription)))
            }
        }
    }
}
