@preconcurrency import AVFoundation
import CrewbaseSpeech
import Foundation
// WhisperKit is built in Swift 5 mode and doesn't mark its pipeline Sendable. Every use of it goes
// through the `WhisperEngine` actor below, one call at a time.
@preconcurrency import WhisperKit

/// How a Whisper transcription runs.
public struct WhisperOptions: Sendable, Equatable {
    public var model: WhisperModel
    /// A locale identifier ("en-US"); its language code is passed to Whisper. Nil detects the language.
    public var localeIdentifier: String?
    /// Speak any language, get English text.
    public var translate: Bool
    /// Words to expect, as Whisper's prompt.
    public var vocabulary: [String]

    public init(model: WhisperModel, localeIdentifier: String? = nil, translate: Bool = false, vocabulary: [String] = []) {
        self.model = model
        self.localeIdentifier = localeIdentifier
        self.translate = translate
        self.vocabulary = vocabulary
    }

    /// "en-US" → "en".
    var language: String? {
        guard let id = localeIdentifier, !id.isEmpty else { return nil }
        return Locale(identifier: id).language.languageCode?.identifier ?? String(id.prefix(2)).lowercased()
    }
}

/// Whisper models on this Mac (downloaded from `argmaxinc/whisperkit-coreml` on Hugging Face) and the
/// loaded pipeline. Audio never leaves the Mac; only the model download talks to the network.
public actor WhisperEngine {
    public static let repo = "argmaxinc/whisperkit-coreml"

    /// Where models are kept: `<support folder>/Speech Models`.
    public let modelsDir: URL
    private var loaded: (id: String, kit: WhisperKit)?

    public init(modelsDir: URL) {
        self.modelsDir = modelsDir
    }

    /// The model's folder once downloaded.
    public nonisolated func folder(_ model: WhisperModel) -> URL {
        modelsDir.appendingPathComponent("models/\(Self.repo)/\(model.id)", isDirectory: true)
    }

    public nonisolated func isInstalled(_ model: WhisperModel) -> Bool {
        let folder = folder(model)
        return ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    /// Size on disk, in bytes.
    public nonisolated func installedSize(_ model: WhisperModel) -> Int64 {
        guard let items = FileManager.default.enumerator(at: folder(model), includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// Downloads the model, then loads it once so its tokenizer is cached too (later use works offline).
    public func download(_ model: WhisperModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        _ = try await WhisperKit.download(variant: model.id, downloadBase: modelsDir, from: Self.repo) { value in
            progress(value.fractionCompleted)
        }
        _ = try await kit(for: model)
    }

    public func delete(_ model: WhisperModel) throws {
        if loaded?.id == model.id { loaded = nil }
        let folder = folder(model)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func kit(for model: WhisperModel) async throws -> WhisperKit {
        if let loaded, loaded.id == model.id { return loaded.kit }
        guard isInstalled(model) else { throw SpeechError.modelNotInstalled(language: "Whisper \(model.name)") }
        loaded = nil
        let config = WhisperKitConfig(model: model.id, downloadBase: modelsDir, modelRepo: Self.repo,
                                      modelFolder: folder(model).path, tokenizerFolder: modelsDir,
                                      verbose: false, logLevel: .error, prewarm: false, load: true, download: false)
        let kit = try await WhisperKit(config)
        loaded = (model.id, kit)
        return kit
    }

    private func decoding(_ options: WhisperOptions, kit: WhisperKit) -> DecodingOptions {
        let prompt = options.vocabulary.filter { !$0.isEmpty }.joined(separator: ", ")
        let promptTokens = prompt.isEmpty ? nil
            : kit.tokenizer?.encode(text: " " + prompt).filter { $0 < (kit.tokenizer?.specialTokens.specialTokenBegin ?? .max) }
        return DecodingOptions(task: options.translate ? .translate : .transcribe, language: options.language,
                               temperatureFallbackCount: 2, usePrefillPrompt: options.language != nil,
                               detectLanguage: options.language == nil, skipSpecialTokens: true,
                               withoutTimestamps: true, promptTokens: promptTokens)
    }

    /// 16 kHz mono samples to text.
    public func transcribe(samples: [Float], options: WhisperOptions) async throws -> String {
        guard !samples.isEmpty else { return "" }
        let kit = try await kit(for: options.model)
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: decoding(options, kit: kit))
        return DictationText.clean(results.map(\.text).joined(separator: " "))
    }

    public func transcribe(file: URL, options: WhisperOptions) async throws -> String {
        let kit = try await kit(for: options.model)
        let results = try await kit.transcribe(audioPath: file.path, decodeOptions: decoding(options, kit: kit))
        return DictationText.clean(results.map(\.text).joined(separator: " "))
    }
}

/// Audio and video files through Whisper (attachments and `transcribe_file`).
public struct WhisperFileTranscriber: FileTranscriber {
    public let engine: WhisperEngine
    public let options: WhisperOptions

    public init(engine: WhisperEngine, options: WhisperOptions) {
        self.engine = engine
        self.options = options
    }

    public func transcribe(_ url: URL, localeIdentifier: String?) async throws -> String {
        var options = options
        if let localeIdentifier { options.localeIdentifier = localeIdentifier }
        return try await engine.transcribe(file: url, options: options)
    }
}

/// Live dictation through Whisper: microphone audio collects at 16 kHz, the words so far are re-read about
/// once a second as a guess, and the whole recording is read once more when dictation stops.
public final class WhisperLiveRecognizer: BufferRecognizer, @unchecked Sendable {
    // `samples`, `continuation` and `pass` are guarded by `lock`.
    private let lock = NSLock()
    private var samples: [Float] = []
    private var readUpTo = 0
    private var continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation?
    private var loop: Task<Void, Never>?
    private var finished = false
    private let engine: WhisperEngine
    private let options: WhisperOptions
    public let format: AVAudioFormat

    public init(engine: WhisperEngine, options: WhisperOptions) {
        self.engine = engine
        self.options = options
        self.format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    }

    public func append(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let chunk = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        lock.withLock { samples.append(contentsOf: chunk) }
    }

    public func updates() -> AsyncThrowingStream<TranscriptUpdate, any Error> {
        let (stream, continuation) = AsyncThrowingStream<TranscriptUpdate, any Error>.makeStream()
        lock.withLock { self.continuation = continuation }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1000))
                guard let self, !Task.isCancelled else { return }
                await self.readGuess()
            }
        }
        return stream
    }

    private func snapshot() -> (samples: [Float], isNew: Bool, done: Bool) {
        lock.withLock {
            let isNew = samples.count - readUpTo >= 8_000
            if isNew { readUpTo = samples.count }
            return (samples, isNew, finished)
        }
    }

    private func readGuess() async {
        let (audio, isNew, done) = snapshot()
        guard isNew, !done else { return }
        do {
            let text = try await engine.transcribe(samples: audio, options: options)
            lock.withLock { if !finished { continuation?.yield(.volatile(text)) } }
        } catch {
            // A guess that fails is skipped; the final read reports errors.
        }
    }

    public func finish() async {
        loop?.cancel()
        let audio: [Float] = lock.withLock {
            finished = true
            return samples
        }
        do {
            let text = try await engine.transcribe(samples: audio, options: options)
            lock.withLock {
                continuation?.yield(.final(text))
                continuation?.finish()
                continuation = nil
            }
        } catch {
            lock.withLock {
                continuation?.finish(throwing: error)
                continuation = nil
            }
        }
    }

    public func cancel() async {
        loop?.cancel()
        lock.withLock {
            finished = true
            continuation?.finish()
            continuation = nil
        }
    }
}
