import CrewbaseSpeech
import Observation
import SwiftUI
import UIKit

/// Dictation in the phone's composer (PRD 7.21): tap the mic, the words go into the field live and stay
/// editable, tap again (or Return) to stop. Recognition is on-device; nothing is sent until Send.
@MainActor
@Observable
final class MobileDictation {
    enum Phase: Equatable { case idle, starting, listening, finishing }

    private(set) var phase: Phase = .idle
    private(set) var level: Float = 0
    private(set) var error: String?
    /// A permission is off: offer Open Settings.
    private(set) var permissionDenied = false

    @ObservationIgnored private let engine = LiveDictation()
    @ObservationIgnored private var text: DictationText?
    @ObservationIgnored private var setText: ((String) -> Void)?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var engineSession = -1
    #if DEBUG
    /// `-debugSpeechFile <path>`: plays a file instead of using the microphone (Simulator checks).
    @ObservationIgnored private let debugSource = UserDefaults.standard.string(forKey: "debugSpeechFile").map { URL(fileURLWithPath: $0) }
    #endif

    init() {
        engine.onUpdate = { [weak self] update in self?.received(update) }
        engine.onLevel = { [weak self] level in
            guard let self, self.phase == .listening, self.engineSession == self.session else { return }
            self.level = level
        }
        engine.onEnd = { [weak self] error in self?.ended(error) }
    }

    var isActive: Bool { phase != .idle }

    func start(current: String, setText: @escaping (String) -> Void) {
        guard !isActive else { return }
        session += 1
        let started = session
        error = nil
        permissionDenied = false
        text = DictationText(original: current)
        self.setText = setText
        phase = .starting
        var source = LiveDictation.Source.microphone
        #if DEBUG
        if let debugSource { source = .file(debugSource) }
        #endif
        enqueue { [weak self] in
            guard let self, self.session == started else { return }
            self.engineSession = started
            do {
                try await self.engine.start(localeIdentifier: nil, source: source)
                if self.session == started, self.phase == .starting { self.phase = .listening }
            } catch {
                if self.session == started { self.fail(error) }
            }
        }
    }

    /// Stops and keeps the words; `then` runs once the last words are in.
    func stop(then: (() -> Void)? = nil) {
        switch phase {
        case .idle:
            then?()
            return
        case .finishing:
            return
        case .starting:
            cancel()
            return
        case .listening:
            break
        }
        phase = .finishing
        let current = session
        enqueue { [weak self] in
            guard let self else { return }
            await self.engine.stop()
            guard self.session == current else { return }
            self.text?.finish()
            if let text = self.text { self.setText?(text.composed) }
            self.reset()
            then?()
        }
    }

    func cancel() {
        guard isActive else { return }
        session += 1
        if let original = text?.original { setText?(original) }
        reset()
        enqueue { [weak self] in await self?.engine.cancel() }
    }

    /// Engine work runs in order, so a quick cancel and start never overlap.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    /// The person typed while it listens.
    func edited(_ value: String) {
        guard isActive else { return }
        text?.composerChanged(to: value)
    }

    func dismissError() {
        error = nil
        permissionDenied = false
    }

    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func received(_ update: TranscriptUpdate) {
        guard engineSession == session, var text else { return }
        if phase == .starting { phase = .listening }
        text.apply(update)
        self.text = text
        setText?(text.composed)
    }

    private func ended(_ error: Error?) {
        guard engineSession == session, phase == .listening || phase == .starting else { return }
        text?.finish()
        if let text { setText?(text.composed) }
        reset()
        if let error { fail(error) }
    }

    private func fail(_ error: Error) {
        guard !(error is CancellationError) else { return }
        if let original = text?.original { setText?(original) }
        reset()
        let speech = error as? SpeechError
        permissionDenied = speech == .microphoneDenied || speech == .speechDenied
        self.error = permissionDenied
            ? String(localized: "Crewbase needs the microphone and speech recognition to dictate. Turn them on in Settings.")
            : error.localizedDescription
    }

    private func reset() {
        phase = .idle
        level = 0
        text = nil
    }
}

/// "Listening…" with a level meter, above the phone's composer.
struct DictationStatusBar: View {
    let dictation: MobileDictation

    var body: some View {
        HStack(spacing: 8) {
            if dictation.isActive {
                MobileLevelMeter(level: dictation.phase == .listening ? dictation.level : 0)
                Text(status).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accentText)
                Spacer()
                Button(String(localized: "Cancel")) { dictation.cancel() }
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
            } else if let error = dictation.error {
                Image(systemName: "mic.slash").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.error)
                Text(error).font(.system(size: 12.5)).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if dictation.permissionDenied {
                    Button(String(localized: "Open Settings")) { dictation.openSettings() }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accentText)
                }
                Button { dictation.dismissError() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel(String(localized: "Dismiss"))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var status: String {
        switch dictation.phase {
        case .starting: String(localized: "Starting…")
        case .finishing: String(localized: "Finishing…")
        default: String(localized: "Listening…")
        }
    }
}

struct MobileLevelMeter: View {
    let level: Float
    private static let weights: [Float] = [0.55, 0.85, 1, 0.8, 0.5]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(Array(Self.weights.enumerated()), id: \.offset) { _, weight in
                Capsule().fill(Theme.accent)
                    .frame(width: 3.5, height: max(3.5, 16 * CGFloat(min(1, level * weight * 1.3))))
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}
