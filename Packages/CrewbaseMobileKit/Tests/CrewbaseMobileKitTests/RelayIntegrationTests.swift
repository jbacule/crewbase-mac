import CryptoKit
import Foundation
import Testing
@testable import CrewbaseMobileKit

/// Runs against a relay started with `npm run dev` in `relay/`:
/// `CREWBASE_RELAY_URL=http://localhost:8787 swift test --filter Relay`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CREWBASE_RELAY_URL"] != nil))
struct RelayIntegrationTests {
    let base = ProcessInfo.processInfo.environment["CREWBASE_RELAY_URL"] ?? ""

    final class Reader: @unchecked Sendable {
        var iterator: AsyncStream<TextSocket.Event>.Iterator
        init(_ socket: TextSocket) { iterator = socket.events.makeAsyncIterator() }

        func next(_ seconds: Double = 5) async throws -> TextSocket.Event {
            try await withThrowingTaskGroup(of: TextSocket.Event?.self) { group in
                group.addTask { await self.iterator.next() }
                group.addTask {
                    try await Task.sleep(for: .seconds(seconds))
                    return nil
                }
                let first = try await group.next()!
                group.cancelAll()
                guard let event = first else { throw CancellationError() }
                return event
            }
        }

        func envelope() async throws -> RelayEnvelope {
            while true {
                switch try await next() {
                case .open: continue
                case .text(let text): return RelayEnvelope.decode(text)!
                case .closed(let code, let reason): throw NSError(domain: "closed", code: code, userInfo: [NSLocalizedDescriptionKey: reason ?? ""])
                }
            }
        }

        func closeCode() async throws -> Int {
            while true {
                if case .closed(let code, _) = try await next() { return code }
            }
        }
    }

    @Test func pairExchangeRevoke() async throws {
        let room = MobileRandom.token()
        let macSecret = MobileRandom.token(bytes: 32)
        let macKey = Curve25519.KeyAgreement.PrivateKey()
        let mac = TextSocket(url: RelayPaths.mac(base: base, room: room)!, bearer: macSecret)
        let macIn = Reader(mac)
        guard case .open = try await macIn.next() else { Issue.record("mac not open"); return }

        // Someone else can't take the room.
        let thief = TextSocket(url: RelayPaths.mac(base: base, room: room)!, bearer: MobileRandom.token(bytes: 32))
        #expect(try await Reader(thief).closeCode() != 1000)

        let code = MobileRandom.pairingCode()
        mac.send(RelayEnvelope(t: .pairOpen, code: code, exp: Int64(Date().timeIntervalSince1970 * 1000) + 60_000).encoded())
        try await Task.sleep(for: .milliseconds(200))

        // A wrong code is refused.
        let device = MobileRandom.token()
        let wrong = TextSocket(url: RelayPaths.pair(base: base, room: room, device: device, code: "WRONGCODE1")!)
        #expect(try await Reader(wrong).closeCode() != 1000)

        let phoneKey = Curve25519.KeyAgreement.PrivateKey()
        let phoneKeys = try SessionKeys(privateKey: phoneKey, peerPublicKey: macKey.publicKey.rawRepresentation, roomId: room, deviceId: device)
        let pairing = TextSocket(url: RelayPaths.pair(base: base, room: room, device: device, code: code)!)
        let pairIn = Reader(pairing)
        guard case .open = try await pairIn.next() else { Issue.record("pair not open"); return }
        var sealer = Sealer(key: phoneKeys.deviceToMac)
        let request = try JSONEncoder().encode(PairingRequest(code: code, deviceName: "Test iPhone", model: "iPhone"))
        pairing.send(RelayEnvelope(t: .pair, b: try sealer.seal(request).base64EncodedString(),
                                   pub: phoneKey.publicKey.rawRepresentation.base64URL).encoded())

        let pairEnv = try await macIn.envelope()
        #expect(pairEnv.t == .pair)
        #expect(pairEnv.device == device)
        let macKeys = try SessionKeys(privateKey: macKey, peerPublicKey: Data(base64URL: pairEnv.pub!)!, roomId: room, deviceId: device)
        var macOpener = Opener(key: macKeys.deviceToMac)
        let opened = try JSONDecoder().decode(PairingRequest.self, from: macOpener.open(Data(base64Encoded: pairEnv.b!)!))
        #expect(opened.deviceName == "Test iPhone")
        #expect(opened.code == code)

        mac.send(RelayEnvelope(t: .allow, device: device, token: SessionKeys.tokenHash(macKeys.relayToken)).encoded())
        #expect(try await pairIn.envelope().t == .paired)

        // The code worked once.
        let again = TextSocket(url: RelayPaths.pair(base: base, room: room, device: MobileRandom.token(), code: code)!)
        #expect(try await Reader(again).closeCode() != 1000)

        // A frame sent while the phone is away waits in the queue.
        var macSealer = Sealer(key: macKeys.macToDevice)
        let early = try FrameCoding.encode(.welcome(version: 1, macName: "Mac"))
        mac.send(RelayEnvelope(t: .msg, device: device, b: try macSealer.seal(early).base64EncodedString()).encoded())
        try await Task.sleep(for: .milliseconds(200))

        let phone = TextSocket(url: RelayPaths.device(base: base, room: room, device: device)!, bearer: phoneKeys.relayToken)
        let phoneIn = Reader(phone)
        var phoneOpener = Opener(key: phoneKeys.macToDevice)
        #expect(try await phoneIn.envelope() == RelayEnvelope(t: .presence, online: true))
        let queued = try await phoneIn.envelope()
        #expect(try FrameCoding.decode(phoneOpener.open(Data(base64Encoded: queued.b!)!)) == .welcome(version: 1, macName: "Mac"))
        #expect(try await macIn.envelope() == RelayEnvelope(t: .presence, device: device, online: true))

        var phoneSealer = Sealer(key: phoneKeys.deviceToMac)
        let hello = try FrameCoding.encode(.hello(version: 1, deviceName: "Test iPhone", model: "iPhone"))
        phone.send(RelayEnvelope(t: .msg, b: try phoneSealer.seal(hello).base64EncodedString()).encoded())
        let fromPhone = try await macIn.envelope()
        #expect(fromPhone.device == device)
        #expect(try FrameCoding.decode(macOpener.open(Data(base64Encoded: fromPhone.b!)!)) == .hello(version: 1, deviceName: "Test iPhone", model: "iPhone"))

        // Remove: the socket closes and the token stops working.
        mac.send(RelayEnvelope(t: .revoke, device: device).encoded())
        #expect(try await phoneIn.closeCode() == 4003)
        let back = TextSocket(url: RelayPaths.device(base: base, room: room, device: device)!, bearer: phoneKeys.relayToken)
        #expect(try await Reader(back).closeCode() != 1000)
        mac.close()
    }
}
