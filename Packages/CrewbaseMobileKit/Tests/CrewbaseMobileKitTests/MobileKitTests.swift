import CryptoKit
import Foundation
import Testing
@testable import CrewbaseMobileKit

@Suite struct MobileKitTests {
    func pair() throws -> (SessionKeys, SessionKeys) {
        let mac = Curve25519.KeyAgreement.PrivateKey()
        let phone = Curve25519.KeyAgreement.PrivateKey()
        let macSide = try SessionKeys(privateKey: mac, peerPublicKey: phone.publicKey.rawRepresentation, roomId: "room1", deviceId: "dev1")
        let phoneSide = try SessionKeys(privateKey: phone, peerPublicKey: mac.publicKey.rawRepresentation, roomId: "room1", deviceId: "dev1")
        return (macSide, phoneSide)
    }

    @Test func bothSidesDeriveTheSameKeysAndToken() throws {
        let (mac, phone) = try pair()
        #expect(mac.relayToken == phone.relayToken)
        #expect(mac.relayToken.count == 64)
        var sealer = Sealer(key: mac.macToDevice)
        var opener = Opener(key: phone.macToDevice)
        let box = try sealer.seal(Data("hello".utf8))
        #expect(try opener.open(box) == Data("hello".utf8))
    }

    @Test func otherDeviceOrRoomGetsDifferentKeys() throws {
        let mac = Curve25519.KeyAgreement.PrivateKey()
        let phone = Curve25519.KeyAgreement.PrivateKey()
        let a = try SessionKeys(privateKey: mac, peerPublicKey: phone.publicKey.rawRepresentation, roomId: "r", deviceId: "d1")
        let b = try SessionKeys(privateKey: mac, peerPublicKey: phone.publicKey.rawRepresentation, roomId: "r", deviceId: "d2")
        #expect(a.relayToken != b.relayToken)
        var sealer = Sealer(key: a.macToDevice)
        var opener = Opener(key: b.macToDevice)
        #expect(throws: MobileCryptoError.badBox) { try opener.open(try sealer.seal(Data("x".utf8))) }
    }

    @Test func directionsUseDifferentKeys() throws {
        let (mac, phone) = try pair()
        var sealer = Sealer(key: mac.macToDevice)
        var wrong = Opener(key: phone.deviceToMac)
        #expect(throws: MobileCryptoError.badBox) { try wrong.open(try sealer.seal(Data("x".utf8))) }
    }

    @Test func replayAndTamperingAreRejected() throws {
        let (mac, phone) = try pair()
        var sealer = Sealer(key: phone.deviceToMac)
        var opener = Opener(key: mac.deviceToMac)
        let first = try sealer.seal(Data("1".utf8))
        let second = try sealer.seal(Data("2".utf8))
        _ = try opener.open(first)
        _ = try opener.open(second)
        #expect(throws: MobileCryptoError.replay) { try opener.open(first) }
        var tampered = try sealer.seal(Data("3".utf8))
        tampered[tampered.count - 1] ^= 1
        #expect(throws: MobileCryptoError.badBox) { try opener.open(tampered) }
        // A new connection (new prefix) starts its own counter.
        var sealer2 = Sealer(key: phone.deviceToMac)
        #expect(try opener.open(try sealer2.seal(Data("4".utf8))) == Data("4".utf8))
    }

    @Test func pairingOfferRoundTripsThroughURL() throws {
        let offer = PairingOffer(relay: "https://relay.example.workers.dev", room: "abc", macKey: Data([1, 2, 255]).base64URL,
                                 code: "ABCDEFGHJK", exp: 123, mac: "Jo’s MacBook")
        #expect(offer.url.absoluteString.hasPrefix("crewbase://pair?d="))
        #expect(PairingOffer(url: offer.url) == offer)
        #expect(PairingOffer(string: offer.url.absoluteString + "\n") == offer)
        #expect(offer.macPublicKey == Data([1, 2, 255]))
        #expect(PairingOffer(string: "https://example.com") == nil)
    }

    @Test func framesRoundTrip() throws {
        let frames: [MFrame] = [
            .hello(version: 1, deviceName: "iPhone", model: "iPhone17,1"),
            .subscribe(.thread(agentId: "a", threadId: "t")),
            .command(id: "c1", .send(chat: .agent(agentId: "a", threadId: nil), text: "hi", uploadIds: [])),
            .command(id: "c2", .answer(needsYouId: "n", kind: .command, allow: true, always: false)),
            .upload(id: "u", name: "photo.jpg", index: 0, count: 1, data: Data([0, 1, 2])),
            .runDelta(chat: .channel("c"), messageId: "m", text: "partial"),
            .snapshot(MSnapshot(macName: "Mac", spaces: [], agents: [], channels: [], needsYou: [], templates: [], at: 1)),
        ]
        for frame in frames {
            #expect(try FrameCoding.decode(FrameCoding.encode(frame)) == frame)
        }
    }

    @Test func chunksReassembleInAnyOrder() {
        let data = Data((0..<(FrameCoding.chunkSize * 2 + 10)).map { UInt8($0 % 251) })
        let parts = FrameCoding.chunks(data)
        #expect(parts.count == 3)
        var assembler = ChunkAssembler()
        #expect(assembler.add(key: "k", index: 2, count: 3, data: parts[2]) == nil)
        #expect(assembler.add(key: "k", index: 0, count: 3, data: parts[0]) == nil)
        #expect(assembler.add(key: "k", index: 1, count: 3, data: parts[1]) == data)
        #expect(assembler.add(key: "k", index: 5, count: 3, data: Data()) == nil)
    }

    @Test func relayPathsUseWebSocketSchemes() {
        #expect(RelayPaths.mac(base: "https://r.workers.dev/", room: "x")?.absoluteString == "wss://r.workers.dev/v1/rooms/x/mac")
        #expect(RelayPaths.device(base: "http://localhost:8787", room: "x", device: "d")?.absoluteString == "ws://localhost:8787/v1/rooms/x/device/d")
        #expect(RelayEnvelope.decode(RelayEnvelope(t: .msg, device: "d", b: "abc").encoded()) == RelayEnvelope(t: .msg, device: "d", b: "abc"))
    }
}

@Suite struct PlanFrameTests {
    @Test func runPlanRoundTrips() throws {
        let items = [MPlanItem(text: "Write tests", status: .completed),
                     MPlanItem(text: "Fix the bug", activeForm: "Fixing the bug", status: .inProgress),
                     MPlanItem(text: "Ship it")]
        let frame = MFrame.runPlan(chat: .thread(agentId: "a", threadId: "t"), messageId: "m", items: items)
        let back = try FrameCoding.decode(FrameCoding.encode(frame))
        guard case let .runPlan(ref, messageId, decoded) = back else { Issue.record("Wrong frame"); return }
        #expect(ref == .thread(agentId: "a", threadId: "t"))
        #expect(messageId == "m")
        #expect(decoded == items)
        #expect(decoded[1].label(working: true) == "Fixing the bug")
        #expect(decoded[1].label(working: false) == "Fix the bug")
    }

    @Test func messageWithoutPlanStillDecodes() throws {
        // A message from an older Mac (or the phone's saved cache) has no `plan` key.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MMessage(id: "m", role: .agent, text: "Hi", createdAt: 1))) as! [String: Any]
        json["plan"] = nil
        let message = try JSONDecoder().decode(MMessage.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(message.plan == nil)
        #expect(message.text == "Hi")
    }
}

@Suite struct PairingSchemeTests {
    @Test func devAndStableLinksDontCross() {
        let offer = PairingOffer(relay: "https://r.example", room: "room", macKey: "key", code: "C0DE", exp: 1, mac: "Mac")
        let stable = offer.url(scheme: PairingOffer.scheme(dev: false))
        let dev = offer.url(scheme: PairingOffer.scheme(dev: true))
        #expect(stable.scheme == "crewbase")
        #expect(dev.scheme == "crewbase-dev")
        #expect(PairingOffer(url: dev, scheme: "crewbase-dev") == offer)
        #expect(PairingOffer(url: dev, scheme: "crewbase") == nil)
        #expect(PairingOffer(url: stable, scheme: "crewbase-dev") == nil)
        // Tests have no CrewbaseEnvironment key, so they act as the stable app.
        #expect(PairingOffer.appScheme == "crewbase")
        #expect(offer.url.scheme == "crewbase")
    }
    // MARK: Next prompt suggestion (PRD 7.24)

    @Test func suggestionFieldIsOptionalBothWays() throws {
        let message = MMessage(id: "m", role: .agent, text: "Done.", createdAt: 5, suggestion: "Run the tests again")
        let frame = MFrame.messages(.thread(agentId: "a", threadId: "t"), upserts: [message], removed: [])
        #expect(try FrameCoding.decode(FrameCoding.encode(frame)) == frame)

        // A Mac without the field: the phone decodes the message with no suggestion.
        // (Dropped as a key: JSONEncoder's key order isn't fixed, so cutting text out of the string was flaky.)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
        object["suggestion"] = nil
        let json = try #require(String(data: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
        #expect(!json.contains("suggestion"))
        let old = try JSONDecoder().decode(MMessage.self, from: Data(json.utf8))
        #expect(old.suggestion == nil)
        #expect(old.text == "Done.")

        // An older phone's own copy of MMessage (no field) still decodes the new payload.
        struct OldMessage: Decodable { var id: String; var text: String; var createdAt: Int64 }
        let decoded = try JSONDecoder().decode(OldMessage.self, from: JSONEncoder().encode(message))
        #expect(decoded.id == "m")
    }

    @Test func composerShowsOnlyTheLatestFinishedReplysSuggestion() {
        let user = MMessage(id: "u", role: .user, text: "Fix it", createdAt: 1)
        let reply = MMessage(id: "r", role: .agent, text: "Fixed.", createdAt: 2, suggestion: "Open a PR")
        #expect(MNextPrompt.current(in: [user, reply], busy: false)?.suggestion == "Open a PR")
        #expect(MNextPrompt.current(in: [user, reply], busy: true) == nil)
        #expect(MNextPrompt.current(in: [user, reply], busy: false, dismissed: ["r"]) == nil)
        #expect(MNextPrompt.current(in: [reply, user], busy: false) == nil)
        var streaming = reply
        streaming.streaming = true
        #expect(MNextPrompt.current(in: [user, streaming], busy: false) == nil)
        var failed = reply
        failed.error = "Couldn't run"
        #expect(MNextPrompt.current(in: [user, failed], busy: false) == nil)
        let plain = MMessage(id: "p", role: .agent, text: "Hi", createdAt: 3)
        #expect(MNextPrompt.current(in: [user, plain], busy: false) == nil)
    }

    // MARK: Phase 22: queued messages and Send Now (PRD 7.25)

    @Test func snapshotQueueIsOptionalBothWays() throws {
        let queued = [MQueued(id: "q1", chat: .thread(agentId: "a", threadId: "t"), text: "also this"),
                      MQueued(id: "q2", chat: .channel("c"), text: "and this", sending: true, fileCount: 1)]
        let snapshot = MSnapshot(macName: "Mac", spaces: [], agents: [], channels: [], needsYou: [], templates: [], at: 1,
                                 queued: queued)
        let frame = MFrame.snapshot(snapshot)
        #expect(try FrameCoding.decode(FrameCoding.encode(frame)) == frame)

        // A Mac before Phase 22 sends no `queued`: the phone shows no queue.
        let old = MSnapshot(macName: "Mac", spaces: [], agents: [], channels: [], needsYou: [], templates: [], at: 1)
        let json = try #require(String(data: JSONEncoder().encode(old), encoding: .utf8))
        #expect(!json.contains("queued"))
        #expect(try JSONDecoder().decode(MSnapshot.self, from: Data(json.utf8)).queued == nil)

        // An older phone's own MSnapshot (no field) still decodes the new payload.
        struct OldSnapshot: Decodable { var macName: String; var at: Int64 }
        #expect(try JSONDecoder().decode(OldSnapshot.self, from: JSONEncoder().encode(snapshot)).macName == "Mac")
    }

    @Test func queueCommandsRoundTripAndOldMacsDropThem() throws {
        let chat = ChatRef.thread(agentId: "a", threadId: "t")
        for command in [MCommand.sendQueuedNow(chat: chat, id: "q1"), .removeQueued(chat: .channel("c"), id: "q2"),
                        .editQueued(chat: chat, id: "q1", text: "changed")] {
            let frame = MFrame.command(id: "1", command)
            #expect(try FrameCoding.decode(FrameCoding.encode(frame)) == frame)
        }
        // A Mac whose MCommand lacks the case can't decode the frame; FrameCoding failures are dropped (`try?`).
        enum OldCommand: Codable { case stop(chat: ChatRef) }
        enum OldFrame: Codable { case command(id: String, OldCommand) }
        let data = try FrameCoding.encode(.command(id: "1", .sendQueuedNow(chat: chat, id: "q1")))
        #expect((try? JSONDecoder().decode(OldFrame.self, from: data)) == nil)
        // While the commands it knows still decode.
        let stop = try FrameCoding.encode(.command(id: "2", .stop(chat: chat)))
        #expect((try? JSONDecoder().decode(OldFrame.self, from: stop)) != nil)
    }
}
