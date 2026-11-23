@preconcurrency import AVFoundation
import Foundation
import Speech
#if os(macOS)
import AudioToolbox
import CoreAudio
#endif

/// Live dictation from the microphone (PRD 7.21): words stream out as `TranscriptUpdate`s and the
/// loudness as a 0…1 level, both on the main actor. Recognition is on-device only.
@MainActor
public final class LiveDictation {
    /// Where the sound comes from. `.file` plays a file in real time instead of the microphone (debug
    /// automation and tests without a microphone).
    public enum Source: Sendable, Equatable {
        case microphone
        case file(URL)
    }

    public var onUpdate: ((TranscriptUpdate) -> Void)?
    public var onLevel: ((Float) -> Void)?
    /// The recognizer stopped by itself (an error, or the end of a file source).
    public var onEnd: ((Error?) -> Void)?

    private var engine: AVAudioEngine?
    private var feeder: Task<Void, Never>?
    private var consumer: Task<Void, Never>?
    private var tap: TapProcessor?
    private var stopper: (@Sendable () async -> Void)?
    private var canceller: (@Sendable () async -> Void)?
    /// Ends the update stream when the recognizer doesn't finish by itself after a stop.
    private var finisher: (@Sendable () -> Void)?
    private(set) public var isRunning = false
    /// Bumped by every start and cancel: a start that a cancel overtook while it awaited stops itself.
    private var generation = 0

    public init() {}

    /// What a dictation listens with, beyond the language.
    public struct Options: Sendable {
        /// Words to expect (agent and project names), as recognition hints.
        public var vocabulary: [String]
        /// A Core Audio device UID (Mac); nil is the system default.
        public var inputDeviceID: String?
        /// Another engine (Whisper); nil uses Apple's Speech framework.
        public var recognizer: (any BufferRecognizer)?

        public init(vocabulary: [String] = [], inputDeviceID: String? = nil, recognizer: (any BufferRecognizer)? = nil) {
            self.vocabulary = vocabulary
            self.inputDeviceID = inputDeviceID
            self.recognizer = recognizer
        }
    }

    /// Starts listening. Throws when permission is missing or the language has no on-device model.
    public func start(localeIdentifier: String?, source: Source = .microphone, options: Options = Options()) async throws {
        if isRunning { await cancel() }
        generation += 1
        let current = generation
        if source == .microphone {
            if options.recognizer == nil {
                try await SpeechPermissions.ensureAllowed()
            } else {
                // Whisper needs only the microphone.
                var mic = SpeechPermissions.microphone
                if mic == .notDetermined { mic = await SpeechPermissions.requestMicrophone() }
                guard mic == .granted else { throw SpeechError.microphoneDenied }
            }
        } else if options.recognizer == nil, !SpeechModels.usesSpeechAnalyzer, SpeechPermissions.speech != .granted {
            if await SpeechPermissions.requestSpeech() != .granted { throw SpeechError.speechDenied }
        }
        let levelSink = LevelSink { [weak self] level in self?.onLevel?(level) }
        let updates: AsyncThrowingStream<TranscriptUpdate, any Error>
        let processor: TapProcessor
        let vocabulary = options.vocabulary.filter { !$0.isEmpty }
        if let custom = options.recognizer {
            processor = TapProcessor(target: custom.format, level: levelSink) { buffer in custom.append(buffer) }
            updates = custom.updates()
            stopper = { await custom.finish() }
            canceller = { await custom.cancel() }
        } else if #available(macOS 26, iOS 26, *) {
            let locale = try await SpeechModels.prepare(SpeechModels.locale(localeIdentifier))
            guard current == generation else { throw CancellationError() }
            let recognizer = RecognizerModule.make(locale, longForm: false, live: true)
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recognizer.module]) else {
                throw SpeechError.onDeviceUnavailable(language: SpeechModels.displayName(locale))
            }
            let (inputs, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
            let analyzer = SpeechAnalyzer(modules: [recognizer.module])
            let box = AnalyzerBox(analyzer)
            processor = TapProcessor(target: format, level: levelSink) { buffer in
                inputContinuation.yield(AnalyzerInput(buffer: buffer))
            }
            updates = recognizer.results()
            do {
                if !vocabulary.isEmpty {
                    let context = AnalysisContext()
                    context.contextualStrings[.general] = vocabulary
                    try await analyzer.setContext(context)
                }
                try await analyzer.prepareToAnalyze(in: format)
                try await analyzer.start(inputSequence: inputs)
            } catch {
                inputContinuation.finish()
                await box.analyzer.cancelAndFinishNow()
                throw error
            }
            guard current == generation else {
                inputContinuation.finish()
                await box.analyzer.cancelAndFinishNow()
                throw CancellationError()
            }
            stopper = {
                inputContinuation.finish()
                try? await box.analyzer.finalizeAndFinishThroughEndOfInput()
            }
            canceller = {
                inputContinuation.finish()
                await box.analyzer.cancelAndFinishNow()
            }
        } else {
            let locale = try await SpeechModels.prepare(SpeechModels.locale(localeIdentifier))
            guard current == generation else { throw CancellationError() }
            guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
                throw SpeechError.onDeviceUnavailable(language: SpeechModels.displayName(locale))
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            request.contextualStrings = vocabulary
            let (stream, continuation) = AsyncThrowingStream<TranscriptUpdate, any Error>.makeStream()
            let task = recognizer.recognitionTask(with: request, resultHandler: Self.legacyHandler(continuation))
            processor = TapProcessor(target: nil, level: levelSink) { buffer in request.append(buffer) }
            updates = stream
            let box = LegacyBox(request: request, task: task)
            stopper = { box.request.endAudio() }
            // The final result usually lands well within the wait in `stop()`; then the stream ends anyway.
            finisher = { continuation.finish() }
            canceller = {
                box.task.cancel()
                continuation.finish()
            }
        }
        tap = processor
        isRunning = true
        consumer = Task { [weak self] in
            do {
                for try await update in updates { self?.onUpdate?(update) }
                self?.ended(nil)
            } catch {
                self?.ended(error)
            }
        }
        do {
            switch source {
            case .microphone: try startEngine(processor, inputDeviceID: options.inputDeviceID)
            case .file(let url): try startFile(url, processor: processor)
            }
        } catch {
            await cancel()
            throw error
        }
    }

    private func ended(_ error: Error?) {
        guard isRunning else { return }
        teardownAudio()
        isRunning = false
        onEnd?(error)
    }

    private func startEngine(_ processor: TapProcessor, inputDeviceID: String?) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
        let engine = AVAudioEngine()
        let input = engine.inputNode
        #if os(macOS)
        // The picked microphone; the system default when it's not connected.
        if let uid = inputDeviceID, var device = AudioInputDevice.deviceID(forUID: uid), let unit = input.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        #endif
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.noMicrophone }
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.tapBlock(processor))
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// Plays a file through the recognizer at about real time.
    private func startFile(_ url: URL, processor: TapProcessor) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate / 10)
        feeder = Task.detached { [processor] in
            while !Task.isCancelled {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                      (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0 else { break }
                processor.process(buffer)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Stops listening and waits for the last words.
    public func stop() async {
        guard isRunning else { return }
        teardownAudio()
        if let stopper { await stopper() }
        let timeout = finisher.map { finish in
            Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { finish() }
            }
        }
        await consumer?.value
        timeout?.cancel()
        finishState()
    }

    /// Stops at once; words still pending are dropped.
    public func cancel() async {
        generation += 1
        teardownAudio()
        if let canceller { await canceller() }
        consumer?.cancel()
        finishState()
    }

    private func teardownAudio() {
        feeder?.cancel()
        feeder = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        tap = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        onLevel?(0)
    }

    private func finishState() {
        isRunning = false
        stopper = nil
        canceller = nil
        finisher = nil
        consumer = nil
    }

    // Built outside the main actor: AVAudioEngine and Speech call these on their own threads.

    private nonisolated static func tapBlock(_ processor: TapProcessor) -> AVAudioNodeTapBlock {
        { buffer, _ in processor.process(buffer) }
    }

    private nonisolated static func legacyHandler(
        _ continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
    ) -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                continuation.yield(TranscriptUpdate(text, isFinal: result.isFinal))
                if result.isFinal { continuation.finish() }
            } else if let error {
                let code = (error as NSError).code
                // 1110: no speech detected; 216 and 301: cancelled.
                if [1110, 216, 301].contains(code) { continuation.finish() } else { continuation.finish(throwing: error) }
            }
        }
    }
}

@available(macOS 26, iOS 26, *)
private final class AnalyzerBox: @unchecked Sendable {
    // SpeechAnalyzer is an actor-like type that's safe to call from any task.
    let analyzer: SpeechAnalyzer
    init(_ analyzer: SpeechAnalyzer) { self.analyzer = analyzer }
}

private final class LegacyBox: @unchecked Sendable {
    // The request and task are thread-safe Objective-C objects.
    let request: SFSpeechAudioBufferRecognitionRequest
    let task: SFSpeechRecognitionTask
    init(request: SFSpeechAudioBufferRecognitionRequest, task: SFSpeechRecognitionTask) {
        self.request = request
        self.task = task
    }
}

/// Sends the meter level to the main actor, at most about 20 times a second.
final class LevelSink: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Float = 0
    private var lastSent = Date.distantPast
    private let send: @MainActor (Float) -> Void

    init(_ send: @escaping @MainActor (Float) -> Void) { self.send = send }

    func report(_ raw: Float) {
        lock.lock()
        let level = AudioLevel.smoothed(previous: last, next: raw)
        last = level
        let now = Date()
        let due = now.timeIntervalSince(lastSent) > 0.05
        if due { lastSent = now }
        lock.unlock()
        guard due else { return }
        let send = self.send
        Task { @MainActor in send(level) }
    }
}

/// Runs on the audio thread: measures the level and hands each buffer, converted to the recognizer's
/// format, to `deliver`. Its converter is guarded by a lock.
final class TapProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private let target: AVAudioFormat?
    private var converter: AVAudioConverter?
    private let level: LevelSink
    private let deliver: (AVAudioPCMBuffer) -> Void

    init(target: AVAudioFormat?, level: LevelSink, deliver: @escaping (AVAudioPCMBuffer) -> Void) {
        self.target = target
        self.level = level
        self.deliver = deliver
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        if let data = buffer.floatChannelData, buffer.frameLength > 0 {
            let samples = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
            level.report(AudioLevel.normalized(rms: AudioLevel.rms(samples)))
        }
        lock.lock()
        defer { lock.unlock() }
        guard let target else {
            deliver(buffer)
            return
        }
        if let converted = convert(buffer, to: target) { deliver(converted) }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}
