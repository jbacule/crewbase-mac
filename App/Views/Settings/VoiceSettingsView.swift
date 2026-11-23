import AVFoundation
import CrewbaseCore
import CrewbaseSpeech
import SwiftUI

/// Settings › This Computer › Voice (PRD 7.21): Speech to Text on or off, the engine (Apple Speech or a
/// downloaded Whisper model), language, dictation options, the microphone, permissions and Read Replies
/// Aloud. Everything runs on this Mac.
struct VoiceSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var vocabulary = ""

    private var speech: SpeechModel { model.speech }
    private var settings: SpeechSettings { speech.settings }

    var body: some View {
        SettingsPage(title: String(localized: "Voice"),
                     subtitle: String(localized: "Talk to your agents and hear their replies. Speech is turned into text on this Mac, and nothing is sent until you send it.")) {
            CBCard {
                CBSettingsRow(title: String(localized: "Speech to Text"),
                              subtitle: String(localized: "A mic button in every composer, push to talk, audio attachments as text, and the transcribe_file tool for agents.")) {
                    Toggle(String(localized: "Speech to Text"),
                           isOn: Binding(get: { settings.enabled }, set: { speech.setEnabled($0) }))
                        .toggleStyle(.cb)
                        .labelsHidden()
                }
            }

            if settings.enabled {
                CBSectionLabel(String(localized: "Engine")).padding(.top, 4)
                EngineCard()
                Text("Whisper models download once from Hugging Face (argmaxinc/whisperkit-coreml) and run on this Mac with Core ML. Your audio never leaves this Mac.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)

                CBSectionLabel(String(localized: "Language")).padding(.top, 4)
                languageCard

                CBSectionLabel(String(localized: "Dictation")).padding(.top, 4)
                dictationCard

                CBSectionLabel(String(localized: "Microphone")).padding(.top, 4)
                microphoneCard

                CBSectionLabel(String(localized: "Permissions")).padding(.top, 4)
                CBCard {
                    permissionRow(title: String(localized: "Microphone"), state: speech.microphone, pane: .microphone)
                    CBDivider()
                    permissionRow(title: String(localized: "Speech Recognition"), state: speech.speechPermission, pane: .speech)
                }
            }

            CBSectionLabel(String(localized: "Read Replies Aloud")).padding(.top, 4)
            ReadAloudCard()
        }
        .task { await speech.refreshStatus() }
        .onAppear {
            vocabulary = settings.vocabulary.joined(separator: ", ")
            speech.refreshWhisper()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            speech.refreshPermissions()
        }
    }

    // MARK: Language

    private var languageCard: some View {
        CBCard {
            CBSettingsRow(title: String(localized: "Language"),
                          subtitle: String(localized: "What you speak.")) {
                CBSelect(label: String(localized: "Language"),
                         selection: Binding(get: { settings.localeIdentifier ?? "" },
                                            set: { value in speech.update { $0.localeIdentifier = value.isEmpty ? nil : value } }),
                         options: languageOptions, width: 220)
            }
            CBDivider()
            CBSettingsRow(title: String(localized: "Translate to English"),
                          subtitle: settings.engine == .whisper
                              ? String(localized: "Speak any language; the composer gets English.")
                              : String(localized: "Whisper engines only.")) {
                Toggle(String(localized: "Translate to English"),
                       isOn: Binding(get: { settings.translateToEnglish }, set: { value in speech.update { $0.translateToEnglish = value } }))
                    .toggleStyle(.cb)
                    .labelsHidden()
                    .disabled(settings.engine != .whisper)
            }
        }
    }

    private var languageOptions: [(value: String, title: String)] {
        let system = SpeechModels.displayName(SpeechModels.systemLocale)
        var options: [(value: String, title: String)] = [("", String(localized: "System Language (\(system))"))]
        options += speech.locales.map { ($0.identifier, SpeechModels.displayName($0)) }
        if let saved = settings.localeIdentifier, !options.contains(where: { $0.value == saved }) {
            options.append((saved, SpeechModels.displayName(Locale(identifier: saved))))
        }
        return options
    }

    // MARK: Dictation

    private var dictationCard: some View {
        CBCard {
            CBSettingsRow(title: String(localized: "Send on Release"),
                          subtitle: String(localized: "Push to talk (\(settings.pushToTalk?.display ?? String(localized: "off"))) sends as soon as you let go. Change the keys in Shortcuts.")) {
                toggle(String(localized: "Send on Release"), \.sendOnRelease)
            }
            CBDivider()
            CBSettingsRow(title: String(localized: "Auto Stop"),
                          subtitle: String(localized: "Stop listening after a pause.")) {
                CBSelect(label: String(localized: "Auto Stop"),
                         selection: Binding(get: { settings.autoStopSeconds }, set: { value in speech.update { $0.autoStopSeconds = value } }),
                         options: SpeechSettings.autoStopChoices.map { seconds in
                             (seconds, seconds == 0 ? String(localized: "Off")
                                 : String(localized: "After \(Int(seconds)) Seconds of Silence"))
                         },
                         width: 240)
            }
            CBDivider()
            CBSettingsRow(title: String(localized: "Start and Stop Sounds")) {
                toggle(String(localized: "Start and Stop Sounds"), \.sounds)
            }
            CBDivider()
            CBSettingsRow(title: String(localized: "Remove Filler Words"),
                          subtitle: String(localized: "Leaves out “um”, “uh” and the like.")) {
                toggle(String(localized: "Remove Filler Words"), \.removeFillerWords)
            }
            CBDivider()
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Custom Vocabulary").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                    Text("Names and terms to expect, separated by commas: agents, projects, tools.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                }
                CBTextEditor(placeholder: String(localized: "Crewbase, Dev, WhisperKit, Jira"), text: $vocabulary,
                             minHeight: 44, maxHeight: 110)
                    .onChange(of: vocabulary) { _, value in
                        speech.update { $0.vocabulary = SpeechSettings.parseVocabulary(value) }
                    }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func toggle(_ label: String, _ key: WritableKeyPath<SpeechSettings, Bool>) -> some View {
        Toggle(label, isOn: Binding(get: { settings[keyPath: key] }, set: { value in speech.update { $0[keyPath: key] = value } }))
            .toggleStyle(.cb)
            .labelsHidden()
    }

    // MARK: Microphone

    private var microphoneCard: some View {
        let devices = AudioInputDevice.all()
        var options: [(value: String, title: String)] = [("", String(localized: "System Default"))]
        options += devices.map { ($0.id, $0.name) }
        if let saved = settings.inputDeviceID, !devices.contains(where: { $0.id == saved }) {
            options.append((saved, String(localized: "Not Connected")))
        }
        return CBCard {
            CBSettingsRow(title: String(localized: "Input"),
                          subtitle: String(localized: "The microphone dictation listens to.")) {
                CBSelect(label: String(localized: "Input"),
                         selection: Binding(get: { settings.inputDeviceID ?? "" },
                                            set: { value in speech.update { $0.inputDeviceID = value.isEmpty ? nil : value } }),
                         options: options, width: 240)
            }
        }
    }

    // MARK: Permissions

    private func permissionRow(title: String, state: PermissionState, pane: SpeechModel.PrivacyPane) -> some View {
        CBSettingsRow(title: title, subtitle: permissionDetail(state, speech: pane == .speech)) {
            switch state {
            case .granted:
                CBBadge(text: String(localized: "✓ Granted"), tone: .success)
            case .notDetermined:
                Button(String(localized: "Allow")) {
                    Task { await speech.requestPermissions() }
                }
                .buttonStyle(.cb(.secondary, .small))
            case .denied, .restricted:
                Button(String(localized: "Open System Settings")) { speech.openSystemSettings(pane) }
                    .buttonStyle(.cb(.secondary, .small))
            }
        }
    }

    private func permissionDetail(_ state: PermissionState, speech: Bool) -> String {
        switch state {
        case .granted: speech ? String(localized: "Used by Apple Speech.") : String(localized: "Allowed.")
        case .notDetermined: String(localized: "macOS asks the first time you dictate.")
        case .denied: speech ? String(localized: "Turned off. Apple Speech needs it; Whisper doesn't.")
            : String(localized: "Turned off. Dictation needs it.")
        case .restricted: String(localized: "Blocked on this Mac.")
        }
    }
}

/// Apple Speech, or one of the Whisper models with Download, Use and Delete.
private struct EngineCard: View {
    @Environment(AppModel.self) private var model

    private var speech: SpeechModel { model.speech }

    var body: some View {
        CBCard {
            engineRow(title: String(localized: "Apple Speech"), subtitle: appleDetail,
                      selected: speech.settings.engine == .apple) {
                appleTrailing
            } use: {
                speech.update { $0.engine = .apple }
            }
            ForEach(WhisperModel.all) { whisper in
                CBDivider()
                engineRow(title: "Whisper \(whisper.name)", subtitle: whisperDetail(whisper),
                          selected: speech.settings.engine == .whisper && speech.settings.whisperModel == whisper.id
                              && speech.isInstalled(whisper)) {
                    whisperTrailing(whisper)
                } use: {
                    speech.update {
                        $0.engine = .whisper
                        $0.whisperModel = whisper.id
                    }
                }
            }
        }
        if let error = speech.whisperError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12)).foregroundStyle(Theme.error)
                .fixedSize(horizontal: false, vertical: true)
        } else if speech.whisperMissing {
            Label(String(localized: "Download Whisper \(speech.settings.model.name) to use it, or pick Apple Speech."),
                  systemImage: "info.circle")
                .font(.system(size: 12)).foregroundStyle(Theme.waiting)
        }
    }

    private func engineRow<Trailing: View>(title: String, subtitle: String, selected: Bool,
                                           @ViewBuilder trailing: () -> Trailing, use: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(selected ? Theme.accent : Theme.faint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onTapGesture { if !selected { use() } }
    }

    private var appleDetail: String {
        let language = SpeechModels.displayName(speech.locale)
        switch speech.modelStatus {
        case .installed: return String(localized: "Built in. Words appear live as you speak. Ready for \(language).")
        case .notInstalled: return String(localized: "Built in. The \(language) model downloads from Apple once.")
        case .downloading: return String(localized: "Downloading the \(language) model…")
        case .unsupported: return String(localized: "Not available for \(language) on this Mac.")
        case nil: return String(localized: "Built in. Words appear live as you speak.")
        }
    }

    @ViewBuilder private var appleTrailing: some View {
        if speech.modelStatus == .notInstalled, SpeechModels.usesSpeechAnalyzer {
            Button(String(localized: "Download")) { Task { await speech.downloadModel() } }
                .buttonStyle(.cb(.secondary, .small))
        } else if speech.modelStatus == .downloading {
            ProgressView().controlSize(.small)
        }
        if speech.settings.engine != .apple {
            Button(String(localized: "Use")) { speech.update { $0.engine = .apple } }
                .buttonStyle(.cb(.secondary, .small))
        }
    }

    private func whisperDetail(_ whisper: WhisperModel) -> String {
        if speech.isInstalled(whisper) {
            let size = FileSizeText.string(speech.installedSize(whisper))
            return String(localized: "\(whisper.detail) Downloaded, \(size).")
        }
        return String(localized: "\(whisper.detail) About \(whisper.megabytes) MB.")
    }

    @ViewBuilder private func whisperTrailing(_ whisper: WhisperModel) -> some View {
        if let downloading = speech.downloading, downloading.id == whisper.id {
            HStack(spacing: 8) {
                ProgressView(value: downloading.progress).frame(width: 90).tint(Theme.accent)
                Text("\(Int(downloading.progress * 100))%").font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.muted)
            }
        } else if speech.isInstalled(whisper) {
            HStack(spacing: 6) {
                if !(speech.settings.engine == .whisper && speech.settings.whisperModel == whisper.id) {
                    Button(String(localized: "Use")) {
                        speech.update {
                            $0.engine = .whisper
                            $0.whisperModel = whisper.id
                        }
                    }
                    .buttonStyle(.cb(.secondary, .small))
                }
                Button { speech.delete(whisper) } label: { Image(systemName: "trash") }
                    .buttonStyle(CBIconButtonStyle(size: 26))
                    .help("Delete Whisper \(whisper.name)")
                    .accessibilityLabel("Delete Whisper \(whisper.name)")
            }
        } else {
            Button(String(localized: "Download")) { speech.download(whisper) }
                .buttonStyle(.cb(.secondary, .small))
                .disabled(speech.downloading != nil)
        }
    }
}

/// Text to speech for agents' replies, with Apple's voices.
private struct ReadAloudCard: View {
    @Environment(AppModel.self) private var model

    private var speech: SpeechModel { model.speech }
    private var settings: ReadAloudSettings { speech.settings.readAloud }

    var body: some View {
        CBCard {
            CBSettingsRow(title: String(localized: "Read Replies Aloud"),
                          subtitle: String(localized: "Adds Read Aloud to a reply's ⋯ menu.")) {
                toggle(String(localized: "Read Replies Aloud"), \.enabled)
            }
            if settings.enabled {
                CBDivider()
                CBSettingsRow(title: String(localized: "Read after Dictation"),
                              subtitle: String(localized: "When you dictate a message, the reply is read aloud.")) {
                    toggle(String(localized: "Read after Dictation"), \.afterDictation)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Voice")) {
                    CBSelect(label: String(localized: "Voice"),
                             selection: Binding(get: { settings.voiceIdentifier ?? "" },
                                                set: { value in speech.update { $0.readAloud.voiceIdentifier = value.isEmpty ? nil : value } }),
                             options: voiceOptions, width: 240)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Speed")) {
                    HStack(spacing: 10) {
                        CBSlider(label: String(localized: "Speed"),
                                 value: Binding(get: { settings.rate }, set: { value in speech.update { $0.readAloud.rate = value } }),
                                 range: ReadAloudSettings.rateRange, step: 0.05, width: 160)
                        Button(speech.reader.speakingId == "preview" ? String(localized: "Stop") : String(localized: "Preview")) {
                            if speech.reader.speakingId == "preview" {
                                speech.reader.stop()
                            } else {
                                speech.reader.speak(String(localized: "Done. I summarized the last three emails and drafted replies for you to review."),
                                                    id: "preview", settings: settings,
                                                    localeIdentifier: speech.settings.localeIdentifier)
                            }
                        }
                        .buttonStyle(.cb(.secondary, .small))
                    }
                }
            }
        }
    }

    private var voiceOptions: [(value: String, title: String)] {
        [("", String(localized: "System Voice"))]
            + ReadAloud.voices(localeIdentifier: speech.settings.localeIdentifier).map { ($0.identifier, ReadAloud.label($0)) }
    }

    private func toggle(_ label: String, _ key: WritableKeyPath<ReadAloudSettings, Bool>) -> some View {
        Toggle(label, isOn: Binding(get: { settings[keyPath: key] },
                                    set: { value in speech.update { $0.readAloud[keyPath: key] = value } }))
            .toggleStyle(.cb)
            .labelsHidden()
    }
}
