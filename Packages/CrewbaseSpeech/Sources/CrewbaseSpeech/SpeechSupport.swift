import AVFoundation
import Foundation
import Speech

/// Why speech to text couldn't run. Messages are sentence case, shown under the composer or in Settings.
public enum SpeechError: LocalizedError, Sendable, Equatable {
    case microphoneDenied
    case speechDenied
    /// The language has no on-device recognition on this device.
    case onDeviceUnavailable(language: String)
    case modelNotInstalled(language: String)
    case noMicrophone
    case unreadableFile(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            String(localized: "Crewbase can't use the microphone. Allow it in System Settings › Privacy & Security › Microphone.")
        case .speechDenied:
            String(localized: "Speech recognition is turned off for Crewbase. Allow it in System Settings › Privacy & Security › Speech Recognition.")
        case .onDeviceUnavailable(let language):
            String(localized: "On-device speech recognition isn't available for \(language) on this device.")
        case .modelNotInstalled(let language):
            String(localized: "The on-device speech model for \(language) isn't downloaded yet.")
        case .noMicrophone:
            String(localized: "No microphone was found.")
        case .unreadableFile(let name):
            String(localized: "\(name) couldn't be read as audio.")
        case .failed(let reason):
            reason
        }
    }
}

public enum PermissionState: String, Sendable, Equatable {
    case notDetermined, granted, denied, restricted

    public var isDenied: Bool { self == .denied || self == .restricted }
}

/// Microphone and speech recognition permissions (PRD 7.21). Requests show the system prompt once.
public enum SpeechPermissions {
    public static var microphone: PermissionState {
        #if os(macOS)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
        #else
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        case .undetermined: .notDetermined
        @unknown default: .notDetermined
        }
        #endif
    }

    public static var speech: PermissionState { map(SFSpeechRecognizer.authorizationStatus()) }

    static func map(_ status: SFSpeechRecognizerAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    public static func requestMicrophone() async -> PermissionState {
        #if os(macOS)
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        #else
        _ = await AVAudioApplication.requestRecordPermission()
        #endif
        return microphone
    }

    public static func requestSpeech() async -> PermissionState {
        await withCheckedContinuation { (continuation: CheckedContinuation<PermissionState, Never>) in
            SFSpeechRecognizer.requestAuthorization(Self.authorizationHandler(continuation))
        }
    }

    /// Built outside any actor: the callback runs on a background queue.
    private nonisolated static func authorizationHandler(
        _ continuation: CheckedContinuation<PermissionState, Never>
    ) -> @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void {
        { status in continuation.resume(returning: map(status)) }
    }

    /// Asks for whatever is still undetermined and throws when either is denied.
    public static func ensureAllowed() async throws {
        var mic = microphone
        if mic == .notDetermined { mic = await requestMicrophone() }
        guard mic == .granted else { throw SpeechError.microphoneDenied }
        var speech = speech
        if speech == .notDetermined { speech = await requestSpeech() }
        guard speech == .granted else { throw SpeechError.speechDenied }
    }
}

/// Whether the on-device model for a language is there (PRD 7.21).
public enum SpeechModelStatus: Sendable, Equatable {
    case unsupported
    case notInstalled
    case downloading
    case installed
}

/// Languages and on-device models. macOS 26 and iOS 26 use `SpeechAnalyzer` with downloadable models;
/// earlier systems use `SFSpeechRecognizer` with on-device recognition required.
public enum SpeechModels {
    public static var usesSpeechAnalyzer: Bool {
        if #available(macOS 26, iOS 26, *) { return true }
        return false
    }

    /// The device's language for speech: the system language.
    public static var systemLocale: Locale { Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier) }

    /// The saved language (a locale identifier), else the system language.
    public static func locale(_ identifier: String?) -> Locale {
        if let identifier, !identifier.isEmpty { return Locale(identifier: identifier) }
        return systemLocale
    }

    /// Languages with on-device recognition, sorted by name.
    public static func supportedLocales() async -> [Locale] {
        var locales: [Locale]
        if #available(macOS 26, iOS 26, *) {
            locales = SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocales
                : await DictationTranscriber.supportedLocales
        } else {
            locales = SFSpeechRecognizer.supportedLocales().filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }
        }
        var seen = Set<String>()
        locales = locales.filter { seen.insert($0.identifier(.bcp47)).inserted }
        return locales.sorted { displayName($0) < displayName($1) }
    }

    public static func displayName(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// The supported locale closest to `locale`, or nil.
    public static func resolve(_ locale: Locale) async -> Locale? {
        if #available(macOS 26, iOS 26, *) {
            return SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocale(equivalentTo: locale)
                : await DictationTranscriber.supportedLocale(equivalentTo: locale)
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { return nil }
        return recognizer.supportsOnDeviceRecognition ? recognizer.locale : nil
    }

    public static func status(for locale: Locale) async -> SpeechModelStatus {
        guard let resolved = await resolve(locale) else { return .unsupported }
        if #available(macOS 26, iOS 26, *) {
            let module = RecognizerModule.make(resolved, longForm: false)
            switch await AssetInventory.status(forModules: [module.module]) {
            case .installed: return .installed
            case .downloading: return .downloading
            case .supported: return .notInstalled
            case .unsupported: return .unsupported
            @unknown default: return .unsupported
            }
        }
        return .installed
    }

    /// Downloads the on-device model (macOS 26 / iOS 26). Earlier systems manage it in System Settings,
    /// so this does nothing there.
    public static func download(for locale: Locale) async throws {
        guard let resolved = await resolve(locale) else {
            throw SpeechError.onDeviceUnavailable(language: displayName(locale))
        }
        if #available(macOS 26, iOS 26, *) {
            let module = RecognizerModule.make(resolved, longForm: false)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module.module]) {
                try await request.downloadAndInstall()
            }
        }
    }

    /// Makes sure the model is there, downloading it when the system allows. Returns the resolved locale.
    static func prepare(_ locale: Locale) async throws -> Locale {
        guard let resolved = await resolve(locale) else {
            throw SpeechError.onDeviceUnavailable(language: displayName(locale))
        }
        if #available(macOS 26, iOS 26, *) {
            if await status(for: resolved) != .installed { try await download(for: resolved) }
        }
        return resolved
    }
}

/// The `SpeechAnalyzer` module in use: `SpeechTranscriber` where the device has it, else
/// `DictationTranscriber` (both on-device).
@available(macOS 26, iOS 26, *)
struct RecognizerModule: @unchecked Sendable {
    // The transcriber classes are thread-safe; `@unchecked` because the SDK doesn't mark them Sendable on
    // every platform.
    let module: any SpeechModule
    let results: @Sendable () -> AsyncThrowingStream<TranscriptUpdate, any Error>

    static func make(_ locale: Locale, longForm: Bool, live: Bool = false) -> RecognizerModule {
        if SpeechTranscriber.isAvailable {
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                                reportingOptions: live ? [.volatileResults] : [],
                                                attributeOptions: [])
            return RecognizerModule(module: transcriber) {
                stream(transcriber.results) { TranscriptUpdate(String($0.text.characters), isFinal: $0.isFinal) }
            }
        }
        let transcriber = DictationTranscriber(locale: locale, contentHints: longForm ? [] : [.shortForm],
                                               transcriptionOptions: [.punctuation],
                                               reportingOptions: live ? [.volatileResults] : [],
                                               attributeOptions: [])
        return RecognizerModule(module: transcriber) {
            stream(transcriber.results) { TranscriptUpdate(String($0.text.characters), isFinal: $0.isFinal) }
        }
    }

    private static func stream<S: AsyncSequence & Sendable>(
        _ sequence: S, _ map: @escaping @Sendable (S.Element) -> TranscriptUpdate
    ) -> AsyncThrowingStream<TranscriptUpdate, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await element in sequence { continuation.yield(map(element)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
