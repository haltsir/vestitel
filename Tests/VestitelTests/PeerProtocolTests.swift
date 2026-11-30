import Foundation
import Testing
@testable import Vestitel

/// Peer sync, version 1. The derivations are pinned to the test vectors of
/// the wire contract (docs/peer-sync.md in the Android repository, which
/// pins the same values in PeerProtocolTest.derivationVectors), and both
/// roles are run against each other over an in-memory connection.
struct PeerProtocolTests {
    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private static let pubI = Data([4]) + Data(repeating: 0x11, count: 64)
    private static let pubR = Data([4]) + Data(repeating: 0x22, count: 64)
    private static let nonceI = Data(repeating: 0x33, count: 32)
    private static let nonceR = Data(repeating: 0x44, count: 32)
    private static let shared = Data(repeating: 0x55, count: 32)

    @Test func derivationVectors() throws {
        #expect(Self.hex(PeerProtocol.commitment(pub: Self.pubI, nonce: Self.nonceI))
                == "07208f78b05e497dde3961c957dda5301d69666babebfd8159be464283971eb2")
        let transcript = PeerProtocol.transcript(initiator: "AAAA", responder: "BBBB", pubI: Self.pubI, pubR: Self.pubR,
                                                 nonceI: Self.nonceI, nonceR: Self.nonceR)
        #expect(Self.hex(transcript) == "278fb729c28bdb4b1ccf4a39f22dd04c05a6fe24d91e5fb5b8076fe8224452a3")
        #expect(PeerProtocol.code(transcript) == "729961")
        let key = PeerProtocol.pairingKey(shared: Self.shared, transcript: transcript)
        #expect(Self.hex(key) == "6f2f0631c1af64612aa3218022df5407a1b532cf70ae3368b2aceda015146753")
        #expect(Self.hex(PeerProtocol.confirmation(key: key, id: "AAAA"))
                == "52062c78b93e98bc4e6c75bdab8de6a66e10413cf7b30ac031f9f3396817dbab")
        #expect(Self.hex(PeerProtocol.confirmation(key: key, id: "BBBB"))
                == "c3e62c14886aa664851a6a4634be124a53b3722c7ec8e14285378be8952a568c")
        let keys = PeerProtocol.sessionKeys(pairKey: key, nonceI: Self.nonceI, nonceR: Self.nonceR)
        #expect(Self.hex(keys.initiatorToResponder) == "4fe21f71556c66e6d997325d1c2bae8b27467299d3a1c1121cb55239d9e4bdc6")
        #expect(Self.hex(keys.responderToInitiator) == "4f707595f792a232b170f3893df1cb0638207ae2c43d274dc9d4f0e4a0485e91")
        let sealed = try PeerProtocol.seal(key: keys.initiatorToResponder, counter: 0, Data("hello".utf8))
        #expect(Self.hex(sealed) == "b51ef6280bf9778d9a334697624cd8cbe23e087f4f")
        #expect(try PeerProtocol.open(key: keys.initiatorToResponder, counter: 0, sealed) == Data("hello".utf8))
    }

    @Test func sealedFrameOpensOnlyWithItsKeyAndCounter() throws {
        let key = Data(repeating: 7, count: 32)
        let sealed = try PeerProtocol.seal(key: key, counter: 0, Data("document".utf8))
        #expect(throws: PeerError.self) { try PeerProtocol.open(key: Data(repeating: 8, count: 32), counter: 0, sealed) }
        #expect(throws: PeerError.self) { try PeerProtocol.open(key: key, counter: 1, sealed) }
        var tampered = sealed
        tampered[0] ^= 1
        #expect(throws: PeerError.self) { try PeerProtocol.open(key: key, counter: 0, tampered) }
    }

    @Test func codeIsZeroPadded() {
        #expect(PeerProtocol.code(Data([0, 0, 0, 42] + [UInt8](repeating: 9, count: 28))) == "000042")
    }

    // MARK: Both roles, end to end

    /// One direction of an in-memory connection.
    private actor Pipe {
        private var frames: [Data] = []
        private var waiting: CheckedContinuation<Data, Error>?
        private var closed = false

        func put(_ frame: Data) {
            if let waiting { self.waiting = nil; waiting.resume(returning: frame) } else { frames.append(frame) }
        }
        func take() async throws -> Data {
            if !frames.isEmpty { return frames.removeFirst() }
            if closed { throw PeerError(message: "closed") }
            return try await withCheckedThrowingContinuation { waiting = $0 }
        }
        func close() {
            closed = true
            waiting?.resume(throwing: PeerError(message: "closed"))
            waiting = nil
        }
    }

    private final class End: PeerChannel {
        let incoming: Pipe, outgoing: Pipe
        init(incoming: Pipe, outgoing: Pipe) { self.incoming = incoming; self.outgoing = outgoing }
        func readFrame(limit: Int) async throws -> Data {
            let frame = try await incoming.take()
            guard frame.count <= limit else {
                await close()
                throw PeerError(message: "oversized")
            }
            return frame
        }
        func writeFrame(_ frame: Data) async throws { await outgoing.put(frame) }
        func setReadTimeout(_ seconds: TimeInterval) {}
        func close() async { await incoming.close(); await outgoing.close() }
    }

    /// The Mac's half, answering one connection; the connection is closed
    /// when it is done, as a socket would be.
    private static func serving(_ end: End, _ handler: PeerProtocol.Handler) -> Task<Void, Error> {
        Task {
            do {
                try await PeerProtocol.serve(over: end, as: mac, handler: handler)
                await end.close()
            } catch {
                await end.close()
                throw error
            }
        }
    }

    private static func connection() -> (End, End) {
        let a = Pipe(), b = Pipe()
        return (End(incoming: a, outgoing: b), End(incoming: b, outgoing: a))
    }

    private actor Book {
        var keys: [String: Data] = [:]
        var codes: [String] = []
        var failures: [String] = []
        var received: [Data] = []
        func remember(_ peer: PairedPeer) { keys[peer.identity.id] = peer.key }
        func key(_ id: String) -> Data? { keys[id] }
        func saw(code: String) { codes.append(code) }
        func failed(_ error: PeerError) { failures.append(error.code ?? error.message) }
        func got(_ document: Data) { received.append(document) }
    }

    private static let mac = PeerIdentity(id: "MAC-1", name: "Mac")
    private static let phone = PeerIdentity(id: "PHONE-1", name: "Phone")

    private static func handler(_ book: Book, accepts: Bool = true, confirms: Bool = true,
                                reply: Data = Data("mac document".utf8)) -> PeerProtocol.Handler {
        PeerProtocol.Handler(
            keyFor: { await book.key($0) },
            acceptsPairing: { accepts },
            confirmPairing: { _, code in await book.saw(code: code); return confirms },
            paired: { await book.remember($0) },
            pairingFailed: { await book.failed($0) },
            exchange: { _, theirs in await book.got(theirs); return reply }
        )
    }

    @Test func pairThenSync() async throws {
        let macBook = Book(), phoneBook = Book()
        var (near, far) = Self.connection()
        let served = Self.serving(far, Self.handler(macBook))
        let paired = try await PeerProtocol.pair(over: near, as: Self.phone) { peer, code in
            #expect(peer == Self.mac)
            await phoneBook.saw(code: code)
            return true
        }
        try await served.value
        #expect(paired.identity == Self.mac)
        #expect(paired.key.count == 32)
        #expect(await macBook.key(Self.phone.id) == paired.key)
        let shown = await (macBook.codes, phoneBook.codes)
        #expect(shown.0 == shown.1)
        #expect(shown.0.first?.count == 6)

        (near, far) = Self.connection()
        let answered = Self.serving(far, Self.handler(macBook))
        let exchange = try await PeerProtocol.sync(over: near, as: Self.phone, keyFor: { $0 == Self.mac.id ? paired.key : nil },
                                                   document: Data("phone document".utf8), expectedPeer: Self.mac.id)
        try await answered.value
        #expect(exchange.peerID == Self.mac.id)
        #expect(exchange.document == Data("mac document".utf8))
        #expect(await macBook.received == [Data("phone document".utf8)])
    }

    @Test func strangerIsToldItIsUnpaired() async throws {
        let (near, far) = Self.connection()
        let served = Self.serving(far, Self.handler(Book()))
        do {
            _ = try await PeerProtocol.sync(over: near, as: Self.phone, keyFor: { _ in Data(repeating: 1, count: 32) },
                                            document: Data("x".utf8))
            Issue.record("a stranger's sync went through")
        } catch let error as PeerError {
            #expect(error.code == "unpaired")
        }
        await #expect(throws: PeerError.self) { try await served.value }
    }

    @Test func wrongKeyGetsNoAnswer() async throws {
        let book = Book()
        await book.remember(PairedPeer(identity: Self.phone, key: Data(repeating: 1, count: 32)))
        let (near, far) = Self.connection()
        let serving = Self.serving(far, Self.handler(book))
        await #expect(throws: PeerError.self) {
            _ = try await PeerProtocol.sync(over: near, as: Self.phone, keyFor: { _ in Data(repeating: 2, count: 32) },
                                            document: Data("x".utf8))
        }
        await #expect(throws: PeerError.self) { try await serving.value }
        #expect(await book.received.isEmpty)
    }

    @Test func pairingClosedAndCancelled() async throws {
        var (near, far) = Self.connection()
        let closedBook = Book()
        let refused = Self.serving(far, Self.handler(closedBook, accepts: false))
        do {
            _ = try await PeerProtocol.pair(over: near, as: Self.phone) { _, _ in true }
            Issue.record("paired while pairing was closed")
        } catch let error as PeerError {
            #expect(error.code == "pairing-closed")
        }
        await #expect(throws: PeerError.self) { try await refused.value }

        // the Mac's user says the codes differ: the phone hears "cancelled", no key is kept
        (near, far) = Self.connection()
        let book = Book()
        let declined = Self.serving(far, Self.handler(book, confirms: false))
        do {
            _ = try await PeerProtocol.pair(over: near, as: Self.phone) { _, _ in true }
            Issue.record("paired after the other side said no")
        } catch let error as PeerError {
            #expect(error.code == "cancelled")
        }
        await #expect(throws: PeerError.self) { try await declined.value }
        #expect(await book.keys.isEmpty)
        #expect(await book.failures == ["cancelled-here"])
    }

    @Test func otherVersionIsRefused() async throws {
        let (near, far) = Self.connection()
        let served = Self.serving(far, Self.handler(Book()))
        try await near.writeFrame(Data(#"{"t":"hello","v":2,"id":"X","nonce":"AA=="}"#.utf8))
        let reply = try JSONSerialization.jsonObject(with: try await near.readFrame(limit: 1 << 20)) as? [String: Any]
        #expect(reply?["t"] as? String == "error")
        #expect(reply?["code"] as? String == "version")
        await #expect(throws: PeerError.self) { try await served.value }
    }

    @Test func strangerCannotSendALargeFrame() async throws {
        // a listener may face the internet: before a paired id is shown,
        // nothing longer than a control message is read
        let (near, far) = Self.connection()
        let served = Self.serving(far, Self.handler(Book()))
        try await near.writeFrame(Data(repeating: 0x20, count: PeerProtocol.maxControlFrame + 1))
        await #expect(throws: PeerError.self) { try await served.value }
    }

    @Test func pairedDeviceMaySendALargeDocument() async throws {
        let book = Book()
        let key = Data(repeating: 5, count: 32)
        await book.remember(PairedPeer(identity: Self.phone, key: key))
        let large = Data(repeating: 0x41, count: PeerProtocol.maxControlFrame * 4)
        let (near, far) = Self.connection()
        let served = Self.serving(far, Self.handler(book, reply: large))
        let exchange = try await PeerProtocol.sync(over: near, as: Self.phone, keyFor: { _ in key }, document: large,
                                                   expectedPeer: Self.mac.id)
        try await served.value
        #expect(exchange.document == large)
        #expect(await book.received == [large])
    }

    @Test func staleAddressIsToldApart() async throws {
        // whoever answers where the Mac used to be is not the Mac
        let (near, far) = Self.connection()
        let book = Book()
        await book.remember(PairedPeer(identity: Self.phone, key: Data(repeating: 5, count: 32)))
        let served = Self.serving(far, Self.handler(book))
        do {
            _ = try await PeerProtocol.sync(over: near, as: Self.phone, keyFor: { _ in Data(repeating: 5, count: 32) },
                                            document: Data("x".utf8), expectedPeer: "SOME-OTHER-MAC")
            Issue.record("synced with the wrong device")
        } catch let error as PeerError {
            #expect(error.code == "wrong-device")
        }
        await near.close()
        await #expect(throws: PeerError.self) { try await served.value }
        #expect(await book.received.isEmpty)
    }

    @Test func endpointsTravelOnlyWhenPresent() throws {
        var doc = SyncDocument(machineID: "M", machineName: "Mac", updatedAt: .distantPast, feeds: [], articles: [], seen: [:],
                               archive: [], bookmarks: [], removedFeeds: [:], removedBookmarks: [:], archiveClearedAt: nil,
                               settings: nil, settingsUpdatedAt: nil)
        let encoder = AppStore.syncEncoder()
        #expect(!String(decoding: try encoder.encode(doc), as: UTF8.self).contains("endpoints"))
        doc.endpoints = [PeerEndpoint(host: "203.0.113.5", port: 47821)]
        let json = String(decoding: try encoder.encode(doc), as: UTF8.self)
        #expect(json.contains(#""endpoints":[{"host":"203.0.113.5","port":47821}]"#))
        #expect(AppStore.decodeSyncDocument(Data(json.utf8))?.endpoints == doc.endpoints)
        // a version 1 document without the field still decodes
        let plain = try encoder.encode(SyncDocument(machineID: "M", machineName: "Mac", updatedAt: .distantPast, feeds: [],
                                                    articles: [], seen: [:], archive: [], bookmarks: [], removedFeeds: [:],
                                                    removedBookmarks: [:], archiveClearedAt: nil, settings: nil, settingsUpdatedAt: nil))
        #expect(AppStore.decodeSyncDocument(plain)?.endpoints == nil)
    }

    @Test func outsideAddressOverride() {
        #expect(AppStore.hostAndPort("home.example.org")?.host == "home.example.org")
        #expect(AppStore.hostAndPort("home.example.org")?.port == nil)
        #expect(AppStore.hostAndPort("203.0.113.5:50000")?.port == 50000)
        #expect(AppStore.hostAndPort(":50000") == nil)
        #expect(AppStore.hostAndPort("host:0") == nil)
    }

    @Test func typedAddresses() {
        #expect(AppStore.peerEndpoint(from: "192.168.1.20") == .hostPort(host: "192.168.1.20", port: 47821))
        #expect(AppStore.peerEndpoint(from: " studio.local:47899 ") == .hostPort(host: "studio.local", port: 47899))
        #expect(AppStore.peerEndpoint(from: "") == nil)
        #expect(AppStore.peerEndpoint(from: "host:notaport") == nil)
        #expect(AppStore.peerEndpoint(from: "two words") == nil)
    }
}
