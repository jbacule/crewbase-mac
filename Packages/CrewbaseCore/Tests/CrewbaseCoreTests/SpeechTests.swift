import CrewbaseSpeech
import CrewbaseWhisper
import GRDB
import XCTest
@testable import CrewbaseCore

/// A transcriber that returns canned text per file name, and records what it was asked.
private final class StubTranscriber: FileTranscriber, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(String, String?)] = []
    let texts: [String: String]
    let failing: Set<String>
    let isEnabled: Bool

    init(_ texts: [String: String], failing: Set<String> = [], enabled: Bool = true) {
        self.texts = texts
        self.failing = failing
        self.isEnabled = enabled
    }

    var calls: [(String, String?)] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func transcribe(_ url: URL, localeIdentifier: String?) async throws -> String {
        lock.withLock { _calls.append((url.lastPathComponent, localeIdentifier)) }
        if failing.contains(url.lastPathComponent) { throw SpeechError.unreadableFile(url.lastPathComponent) }
        return texts[url.lastPathComponent] ?? ""
    }
}

/// Phase 18: dictation into the composer, push to talk, audio attachments and `transcribe_file`.
final class SpeechTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Agents"))
    }

    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: paths)
    }

    // MARK: Transcript to composer

    func testLiveWordsAppendAfterTheComposerText() {
        var text = DictationText(original: "Hi team,")
        text.apply(.volatile("summarize"))
        XCTAssertEqual(text.composed, "Hi team, summarize")
        text.apply(.volatile("summarize the last"))
        XCTAssertEqual(text.composed, "Hi team, summarize the last")
        text.apply(.final(" Summarize the last three emails "))
        XCTAssertEqual(text.composed, "Hi team, Summarize the last three emails")
        text.apply(.volatile("please"))
        XCTAssertEqual(text.composed, "Hi team, Summarize the last three emails please")
        text.apply(.final("."))
        XCTAssertEqual(text.composed, "Hi team, Summarize the last three emails.")
        XCTAssertEqual(text.transcript, "Summarize the last three emails.")
        XCTAssertTrue(text.heardAnything)
    }

    func testEmptyComposerAndNewLineNeedNoSpace() {
        var empty = DictationText(original: "")
        empty.apply(.volatile("hello   world"))
        XCTAssertEqual(empty.composed, "hello world")
        var newline = DictationText(original: "Notes:\n")
        newline.apply(.final("first point"))
        XCTAssertEqual(newline.composed, "Notes:\nfirst point")
        XCTAssertFalse(DictationText(original: "x").heardAnything)
    }

    func testEditingWhileListeningKeepsTheEditAndGoesOn() {
        var text = DictationText(original: "")
        text.apply(.final("Summarize the emails"))
        text.apply(.volatile("from"))
        XCTAssertFalse(text.composerChanged(to: "Summarize the emails from"), "our own update isn't an edit")
        XCTAssertTrue(text.composerChanged(to: "Summarize the last three emails"))
        XCTAssertEqual(text.composed, "Summarize the last three emails")
        text.apply(.final("from Ana"))
        XCTAssertEqual(text.composed, "Summarize the last three emails from Ana")
        XCTAssertEqual(text.original, "", "Cancel still restores the text from before dictation")
    }

    func testFinishKeepsThePendingGuess() {
        var text = DictationText(original: "Ask")
        text.apply(.volatile("about the build"))
        text.finish()
        XCTAssertEqual(text.composed, "Ask about the build")
        XCTAssertEqual(text.volatile, "")
        XCTAssertEqual(text.settled, "about the build")
    }

    func testLevelMeter() {
        XCTAssertEqual(AudioLevel.normalized(rms: 0), 0)
        XCTAssertEqual(AudioLevel.normalized(rms: 1), 1)
        XCTAssertEqual(AudioLevel.normalized(rms: .nan), 0)
        XCTAssertEqual(AudioLevel.normalized(rms: 0.0001), 0, "below the floor is silence")
        let mid = AudioLevel.normalized(rms: 0.05)
        XCTAssertGreaterThan(mid, 0.3)
        XCTAssertLessThan(mid, 0.9)
        let samples: [Float] = [0.5, -0.5, 0.5, -0.5]
        samples.withUnsafeBufferPointer { XCTAssertEqual(AudioLevel.rms($0), 0.5, accuracy: 1e-6) }
        XCTAssertGreaterThan(AudioLevel.smoothed(previous: 0, next: 1), 0.5, "rises quickly")
        XCTAssertGreaterThan(AudioLevel.smoothed(previous: 1, next: 0), 0.8, "falls slowly")
    }

    func testTranscribableFiles() {
        for name in ["memo.m4a", "a.MP3", "b.wav", "clip.mov", "talk.mp4"] {
            XCTAssertTrue(AudioFiles.isTranscribable(name), name)
        }
        XCTAssertFalse(AudioFiles.isTranscribable("notes.txt"))
        XCTAssertFalse(AudioFiles.isTranscribable("photo.png"))
        XCTAssertTrue(AudioFiles.isVideo("clip.MOV"))
        XCTAssertFalse(AudioFiles.isVideo("memo.m4a"))
    }

    // MARK: Push to talk

    func testPushToTalkHoldAndRelease() {
        var ptt = PushToTalk()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(ptt.pressed(isRepeat: false, at: t0), .start)
        XCTAssertTrue(ptt.isHolding)
        XCTAssertEqual(ptt.pressed(isRepeat: true, at: t0.addingTimeInterval(0.1)), .none, "key repeat")
        XCTAssertEqual(ptt.pressed(isRepeat: false, at: t0.addingTimeInterval(0.2)), .none, "already holding")
        XCTAssertEqual(ptt.released(at: t0.addingTimeInterval(2), sendOnRelease: false, heardAnything: true),
                       .stop(send: false))
        XCTAssertFalse(ptt.isHolding)
        XCTAssertEqual(ptt.released(at: t0.addingTimeInterval(3), sendOnRelease: false, heardAnything: true), .none)
    }

    func testPushToTalkSendOnRelease() {
        var ptt = PushToTalk()
        let t0 = Date(timeIntervalSince1970: 1000)
        _ = ptt.pressed(isRepeat: false, at: t0)
        XCTAssertEqual(ptt.released(at: t0.addingTimeInterval(2), sendOnRelease: true, heardAnything: true), .stop(send: true))
        _ = ptt.pressed(isRepeat: false, at: t0)
        XCTAssertEqual(ptt.released(at: t0.addingTimeInterval(2), sendOnRelease: true, heardAnything: false),
                       .stop(send: false), "nothing heard, nothing sent")
    }

    func testPushToTalkTapEscapeAndInterruption() {
        var ptt = PushToTalk()
        let t0 = Date(timeIntervalSince1970: 1000)
        _ = ptt.pressed(isRepeat: false, at: t0)
        XCTAssertEqual(ptt.released(at: t0.addingTimeInterval(0.1), sendOnRelease: true, heardAnything: false), .cancel)
        _ = ptt.pressed(isRepeat: false, at: t0)
        XCTAssertEqual(ptt.escape(), .cancel)
        XCTAssertEqual(ptt.escape(), .none)
        _ = ptt.pressed(isRepeat: false, at: t0)
        XCTAssertEqual(ptt.interrupted(), .stop(send: false))
        XCTAssertEqual(ptt.interrupted(), .none)
    }

    func testPushToTalkKeyMatching() {
        let spec = SpeechSettings.defaultPushToTalk
        XCTAssertEqual(spec.display, "⌥Space")
        XCTAssertTrue(PushToTalk.matches(spec, keyCode: 49, command: false, option: true, control: false, shift: false))
        XCTAssertFalse(PushToTalk.matches(spec, keyCode: 49, command: true, option: true, control: false, shift: false))
        XCTAssertFalse(PushToTalk.matches(spec, keyCode: 49, command: false, option: false, control: false, shift: false))
        XCTAssertFalse(PushToTalk.matches(spec, keyCode: 40, command: false, option: true, control: false, shift: false))
        XCTAssertTrue(PushToTalk.modifiersReleased(spec, command: false, option: false, control: false, shift: false))
        XCTAssertFalse(PushToTalk.modifiersReleased(spec, command: false, option: true, control: false, shift: true))
    }

    func testSpeechSettingsDefaultsAndPushToTalkOff() throws {
        let decoded = try JSONDecoder().decode(SpeechSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded, SpeechSettings())
        XCTAssertNil(decoded.localeIdentifier)
        XCTAssertFalse(decoded.sendOnRelease)
        XCTAssertEqual(decoded.pushToTalk, SpeechSettings.defaultPushToTalk)
        let off = SpeechSettings(localeIdentifier: "fr-FR", sendOnRelease: true, pushToTalk: nil)
        let round = try JSONDecoder().decode(SpeechSettings.self, from: JSONEncoder().encode(off))
        XCTAssertEqual(round, off, "an explicit null stays off")
        let db = try makeDatabase()
        try db.setSetting(SpeechSettings.key, off)
        XCTAssertEqual(try db.setting(SpeechSettings.key, as: SpeechSettings.self), off)
    }

    func testDictateShortcutStartsUnset() throws {
        XCTAssertTrue(GlobalShortcutAction.allCases.contains(.dictate))
        XCTAssertNil(GlobalShortcuts()[.dictate])
        let old = try JSONDecoder().decode(GlobalShortcuts.self, from: Data(#"{"bindings":{"quickAsk":{"keyCode":40,"key":"K","command":true,"option":true,"control":false,"shift":false}}}"#.utf8))
        XCTAssertNil(old[.dictate])
        XCTAssertNotNil(old[.quickAsk])
    }

    func testListeningLeadsTheIsland() {
        XCTAssertLessThan(IslandItemKind.listening, IslandItemKind.computerUse)
        let muted = IslandChat(id: "a", name: "A", muted: true)
        XCTAssertTrue(IslandItems.allows(muted, .listening))
    }

    // MARK: Audio attachments

    func testAudioAttachmentsBecomeTranscriptsInThePrompt() async {
        let stub = StubTranscriber(["memo.m4a": "Summarize the last three emails.", "clip.mov": ""], failing: ["bad.wav"])
        let note = await AudioTranscripts.note(["uploads/memo.m4a", "uploads/chart.png", "uploads/clip.mov", "uploads/bad.wav"],
                                               workspace: "/w", transcriber: stub, localeIdentifier: "en-US")
        XCTAssertTrue(note.hasPrefix("\n\nTranscripts of the attached audio"))
        XCTAssertTrue(note.contains("uploads/memo.m4a:\nSummarize the last three emails."))
        XCTAssertTrue(note.contains("uploads/clip.mov:\n(no speech)"))
        XCTAssertTrue(note.contains("uploads/bad.wav:\n(couldn't be transcribed:"))
        XCTAssertFalse(note.contains("chart.png"))
        XCTAssertEqual(stub.calls.map(\.0), ["memo.m4a", "clip.mov", "bad.wav"])
        XCTAssertEqual(stub.calls.first?.1, "en-US")
        let none = await AudioTranscripts.note(["uploads/a.png"], workspace: "/w", transcriber: stub, localeIdentifier: nil)
        XCTAssertEqual(none, "")
    }

    func testRunQueueSendsTheTranscriptAndKeepsTheFile() async throws {
        guard let fx = Bundle.module.url(forResource: "claude-2.1.330-hi", withExtension: "jsonl", subdirectory: "Fixtures") else {
            throw XCTSkip("fixture missing")
        }
        let argsFile = tempDir.appendingPathComponent("args.txt")
        let cli = tempDir.appendingPathComponent("claude")
        // Claude runs take the prompt as a stream-json line on stdin (PRD 7.25).
        try "#!/bin/sh\n[ \"$1\" = \"--version\" ] && echo \"fake 1.0\" && exit 0\nhead -n 1 > '\(argsFile.path)'\ncat '\(fx.path)'\n"
            .write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let memo = tempDir.appendingPathComponent("memo.m4a")
        try Data([0, 1, 2]).write(to: memo)
        let attachments = try LibraryScanner.prepareUploads([memo], workspace: URL(fileURLWithPath: agent.workspaceDir))
        let stub = StubTranscriber(["memo.m4a": "Summarize the last three emails."])
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli.path]),
                             secrets: MemorySecretStore(), transcriber: stub)
        await queue.setSpeechLocale("en-GB")
        _ = try await queue.send(agentId: agent.id, threadId: thread.id, text: "Please do this", attachments: attachments)

        let line = try Data(contentsOf: argsFile)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        let content = ((object["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        let args = try XCTUnwrap(content?["text"] as? String)
        XCTAssertTrue(args.contains("uploads/memo.m4a:\nSummarize the last three emails."), args)
        XCTAssertTrue(args.contains("Attached files"), "the file is still listed")
        XCTAssertEqual(stub.calls.first?.1, "en-GB")
        let user = try XCTUnwrap(db.messages(threadId: thread.id).first { $0.role == .user })
        XCTAssertEqual(user.content, "Please do this", "the chat shows what was typed, not the transcript")
        XCTAssertEqual(user.meta.attachments, ["uploads/memo.m4a"])
    }

    // MARK: transcribe_file

    func testTranscribeFileIsScopedToTheAgentsFolders() async throws {
        let db = try makeDatabase()
        let project = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        var agent = try db.createAgent(name: "Builder")
        agent.projectPath = project.path
        try await db.writer.write { [agent] in try agent.update($0) }
        let workspace = URL(fileURLWithPath: agent.workspaceDir)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data([1]).write(to: workspace.appendingPathComponent("memo.m4a"))
        try Data([1]).write(to: project.appendingPathComponent("standup.mp4"))
        try Data([1]).write(to: workspace.appendingPathComponent("notes.txt"))
        let outside = tempDir.appendingPathComponent("secret.wav")
        try Data([1]).write(to: outside)
        try db.setSetting(SpeechSettings.key, SpeechSettings(localeIdentifier: "de-DE"))

        let stub = StubTranscriber(["memo.m4a": "Hallo zusammen.", "standup.mp4": "Ship it."])
        let tools = TranscribeTools(database: db, agentId: agent.id, transcriber: stub)
        XCTAssertEqual(tools.tools().map(\.name), ["transcribe_file"])
        XCTAssertTrue(TranscribeTools.handles("transcribe_file"))

        let memo = await tools.call("transcribe_file", arguments: ["path": "memo.m4a"])
        XCTAssertFalse(memo.isError)
        XCTAssertEqual(memo.text, "Hallo zusammen.")
        XCTAssertEqual(stub.calls.last?.1, "de-DE", "the saved language by default")

        let video = await tools.call("transcribe_file", arguments: ["path": project.appendingPathComponent("standup.mp4").path,
                                                                    "language": "en-US"])
        XCTAssertEqual(video.text, "Ship it.")
        XCTAssertEqual(stub.calls.last?.1, "en-US")

        let escaped = await tools.call("transcribe_file", arguments: ["path": outside.path])
        XCTAssertTrue(escaped.isError)
        let dotdot = await tools.call("transcribe_file", arguments: ["path": "../../secret.wav"])
        XCTAssertTrue(dotdot.isError)
        let text = await tools.call("transcribe_file", arguments: ["path": "notes.txt"])
        XCTAssertTrue(text.isError)
        let missing = await tools.call("transcribe_file", arguments: ["path": "gone.m4a"])
        XCTAssertTrue(missing.isError)
        let empty = await tools.call("transcribe_file", arguments: ["path": ""])
        XCTAssertTrue(empty.isError)
        XCTAssertEqual(stub.calls.count, 2, "nothing outside the agent's folders reached the transcriber")
    }

    // MARK: Voice settings

    func testOldSpeechSettingsGainVoiceDefaults() throws {
        let old = try JSONDecoder().decode(SpeechSettings.self, from: Data(#"{"localeIdentifier":"fr-FR","sendOnRelease":true}"#.utf8))
        XCTAssertTrue(old.enabled)
        XCTAssertEqual(old.engine, .apple)
        XCTAssertEqual(old.model, WhisperModel.default)
        XCTAssertEqual(old.localeIdentifier, "fr-FR")
        XCTAssertTrue(old.sendOnRelease)
        XCTAssertEqual(old.autoStopSeconds, 0)
        XCTAssertTrue(old.sounds)
        XCTAssertFalse(old.removeFillerWords)
        XCTAssertEqual(old.readAloud, ReadAloudSettings())
        XCTAssertFalse(old.readAloud.enabled)
        var all = SpeechSettings(enabled: false, engine: .whisper, whisperModel: "openai_whisper-small", translateToEnglish: true,
                                 autoStopSeconds: 3, sounds: false, removeFillerWords: true, vocabulary: ["Crewbase"],
                                 inputDeviceID: "BuiltInMicrophoneDevice",
                                 readAloud: ReadAloudSettings(enabled: true, voiceIdentifier: "x", rate: 0.6, afterDictation: false))
        all.pushToTalk = nil
        XCTAssertEqual(try JSONDecoder().decode(SpeechSettings.self, from: JSONEncoder().encode(all)), all)
        let unknownEngine = try JSONDecoder().decode(SpeechSettings.self, from: Data(#"{"engine":"parakeet","readAloud":{"rate":9}}"#.utf8))
        XCTAssertEqual(unknownEngine.engine, .apple, "an engine this build doesn't know falls back to Apple")
        XCTAssertEqual(unknownEngine.readAloud.rate, ReadAloudSettings.rateRange.upperBound)
        XCTAssertEqual(WhisperModel.named("nope"), .default)
    }

    func testVocabularyParsing() {
        XCTAssertEqual(SpeechSettings.parseVocabulary("Crewbase, Dev ,\nWhisperKit,, crewbase"), ["Crewbase", "Dev", "WhisperKit"])
        XCTAssertEqual(SpeechSettings.parseVocabulary("  "), [])
    }

    func testFillerWordsAreRemoved() {
        XCTAssertEqual(FillerWords.remove("Um, summarize the uh last three emails"), "Summarize the last three emails")
        XCTAssertEqual(FillerWords.remove("So, um, I think we ship it, uh."), "So, I think we ship it.")
        XCTAssertEqual(FillerWords.remove("Humble umbrella"), "Humble umbrella", "only whole words")
        var text = DictationText(original: "")
        text.removesFillers = true
        text.apply(.final("Um ask Dev to uh fix it"))
        XCTAssertEqual(text.composed, "Ask Dev to fix it")
    }

    func testSilenceTimer() {
        let t0 = Date(timeIntervalSince1970: 100)
        var timer = SilenceTimer(seconds: 3, start: t0)
        XCTAssertFalse(timer.shouldStop(at: t0.addingTimeInterval(2.9)))
        XCTAssertTrue(timer.shouldStop(at: t0.addingTimeInterval(3)))
        timer.level(0.05, at: t0.addingTimeInterval(2))
        XCTAssertTrue(timer.shouldStop(at: t0.addingTimeInterval(3)), "quiet levels aren't speech")
        timer.level(0.6, at: t0.addingTimeInterval(2.5))
        XCTAssertFalse(timer.shouldStop(at: t0.addingTimeInterval(5)))
        timer.words(at: t0.addingTimeInterval(5))
        XCTAssertFalse(timer.shouldStop(at: t0.addingTimeInterval(7.9)))
        XCTAssertTrue(timer.shouldStop(at: t0.addingTimeInterval(8)))
        XCTAssertFalse(SilenceTimer(seconds: 0, start: t0).shouldStop(at: t0.addingTimeInterval(999)), "0 is off")
    }

    func testRepliesAreReadWithoutMarkdown() {
        let reply = """
        # Summary
        Here are **three** emails from [Ana](https://example.com):

        - The *build* is green
        - `main` was merged

        ```swift
        let x = 1
        ```
        | a | b |
        |---|---|
        See https://crewbase.jbacule.com for more.
        """
        XCTAssertEqual(SpokenText.from(markdown: reply), """
        Summary
        Here are three emails from Ana:
        The build is green
        main was merged
        (code)
        See a link for more.
        """)
    }

    func testWhisperModelsAndFolders() {
        XCTAssertEqual(WhisperModel.all.map(\.name), ["Tiny", "Base", "Small", "Large v3 Turbo"])
        XCTAssertEqual(WhisperModel.default.id, "openai_whisper-base")
        let engine = WhisperEngine(modelsDir: tempDir)
        XCTAssertEqual(engine.folder(.default).path, tempDir.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-base").path)
        XCTAssertFalse(engine.isInstalled(.default))
        for name in ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"] {
            try? FileManager.default.createDirectory(at: engine.folder(.default).appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertTrue(engine.isInstalled(.default))
        XCTAssertEqual(SpeechSettings.modelsDir(paths).lastPathComponent, "Speech Models")
    }

    func testSpeechToTextOffLeavesAudioAsFiles() async throws {
        let off = StubTranscriber(["memo.m4a": "hello"], enabled: false)
        let note = await AudioTranscripts.note(["uploads/memo.m4a"], workspace: "/w", transcriber: off, localeIdentifier: nil)
        XCTAssertEqual(note, "")
        XCTAssertTrue(off.calls.isEmpty)

        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Builder")
        XCTAssertEqual(TranscribeTools(database: db, agentId: agent.id, transcriber: off).tools(), [])
        let reply = await TranscribeTools(database: db, agentId: agent.id, transcriber: off).call("transcribe_file", arguments: ["path": "memo.m4a"])
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("turned off"))

        // The settings-driven transcriber follows the saved switch.
        let live = SettingsTranscriber(database: db, whisper: WhisperEngine(modelsDir: tempDir))
        XCTAssertTrue(live.isEnabled)
        XCTAssertEqual(TranscribeTools(database: db, agentId: agent.id).tools().map(\.name), ["transcribe_file"])
        try db.setSetting(SpeechSettings.key, SpeechSettings(enabled: false))
        XCTAssertFalse(live.isEnabled)
        XCTAssertEqual(TranscribeTools(database: db, agentId: agent.id).tools(), [])
    }

    /// Live: downloads Whisper Tiny into CREWBASE_WHISPER_LIVE (a folder) and transcribes a `say` file.
    func testWhisperLive() async throws {
        guard let dir = ProcessInfo.processInfo.environment["CREWBASE_WHISPER_LIVE"] else { throw XCTSkip("live Whisper test") }
        let engine = WhisperEngine(modelsDir: URL(fileURLWithPath: dir))
        let tiny = WhisperModel.all[0]
        if !engine.isInstalled(tiny) { try await engine.download(tiny) { _ in } }
        XCTAssertTrue(engine.isInstalled(tiny))
        let file = tempDir.appendingPathComponent("say.wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", file.path, "--data-format=LEI16@16000", "Summarize the last three emails"]
        try say.run()
        say.waitUntilExit()
        let text = try await WhisperFileTranscriber(engine: engine, options: WhisperOptions(model: tiny, localeIdentifier: "en-US"))
            .transcribe(file, localeIdentifier: nil)
        XCTAssertTrue(text.lowercased().contains("email"), text)
    }

    /// Live: a file made with `say` transcribes on this Mac. Skipped unless CREWBASE_SPEECH_LIVE is set,
    /// since it needs the on-device model.
    func testAppleTranscriberLive() async throws {
        guard ProcessInfo.processInfo.environment["CREWBASE_SPEECH_LIVE"] != nil else { throw XCTSkip("live speech test") }
        let file = tempDir.appendingPathComponent("say.m4a")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", file.path, "--data-format=aac", "Summarize the last three emails"]
        try say.run()
        say.waitUntilExit()
        let text = try await AppleFileTranscriber().transcribe(file, localeIdentifier: "en-US")
        XCTAssertTrue(text.lowercased().contains("summarize"), text)
        XCTAssertTrue(text.lowercased().contains("emails"), text)
    }
}
