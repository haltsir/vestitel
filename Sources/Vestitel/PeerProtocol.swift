import Foundation
import CryptoKit

/// Who a device is to its peers: the sync identity it already has
/// (`machineID`) and the name it shows.
struct PeerIdentity: Equatable {
    let id: String
    let name: String
}

/// The outcome of a pairing: the other device and the 32-byte key the two
/// now share. The key never leaves the two devices.
struct PairedPeer {
    let identity: PeerIdentity
    let key: Data
}

struct PeerError: LocalizedError {
    let message: String
    /// The wire code behind it ("unpaired", "cancelled"…), or
    /// "cancelled-here" for this side's own "no".
    var code: String? = nil
    var errorDescription: String? { message }
}

/// A connection as the protocol sees it: whole frames in, whole frames out.
/// A socket in the app (`PeerSocket`), a pair of queues in the tests.
protocol PeerChannel: AnyObject {
    /// The next frame, refused (and the connection with it) when longer
    /// than `limit`.
    func readFrame(limit: Int) async throws -> Data
    func writeFrame(_ frame: Data) async throws
    /// How long the next reads may wait.
    func setReadTimeout(_ seconds: TimeInterval)
}

/// Vestitel peer sync, version 1. The wire contract is docs/peer-sync.md in
/// the Android repository (with test vectors, pinned here by
/// PeerProtocolTests); the Android app implements the same. Two devices on
/// one network exchange their sync documents directly:
///
/// - **Pairing**, once per pair of devices: an ephemeral P-256 key agreement
///   whose public values both users compare as a six-digit code (commit,
///   reveal, compare: a device in the middle would have to guess the code
///   before seeing it). The result is a shared key.
/// - **Sync**, any time after: fresh nonces from both sides turn the shared
///   key into two one-connection keys; each side sends its document sealed,
///   each merges the other's. Only a paired device can produce a frame that
///   opens.
enum PeerProtocol {
    static let version = 1
    /// Bonjour service type; TXT records `id` (machineID) and `v`.
    static let serviceType = "_vestitel._tcp"
    /// Preferred listening port (so an address can be typed by hand); a
    /// listener that cannot have it takes any free one and advertises that.
    static let defaultPort: UInt16 = 47821
    static let maxFrame = 64 * 1024 * 1024
    /// Control messages are a few hundred bytes. Nothing longer is read
    /// until the other side has shown a paired id: only the sealed document
    /// of a known device may use `maxFrame`. A listener can face the
    /// internet (PortMapper.swift), and a stranger must stay cheap.
    static let maxControlFrame = 64 * 1024
    static let connectTimeout: TimeInterval = 4
    static let syncTimeout: TimeInterval = 30
    /// Two people comparing a code; the prompt gives up 10 s earlier.
    static let pairingTimeout: TimeInterval = 150

    // MARK: Derivations (pure; the spec's test vectors cover these)

    static func sha256(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    static func commitment(pub: Data, nonce: Data) -> Data { sha256(pub, nonce) }

    /// Everything both sides saw, in one hash: the code shown to the users
    /// and the salt of the key both come from it.
    static func transcript(initiator: String, responder: String, pubI: Data, pubR: Data,
                           nonceI: Data, nonceR: Data) -> Data {
        let zero = Data([0])
        return sha256(Data("vestitel-pair-v1".utf8), zero, Data(initiator.utf8), zero, Data(responder.utf8), zero,
                      pubI, pubR, nonceI, nonceR)
    }

    /// Six digits from the transcript: its first four bytes as an unsigned
    /// number, modulo a million, zero-padded.
    static func code(_ transcript: Data) -> String {
        let n = transcript.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return String(format: "%06d", n % 1_000_000)
    }

    static func pairingKey(shared: Data, transcript: Data) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: shared), salt: transcript,
                               info: Data("vestitel-pair-v1 key".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }

    static func confirmation(key: Data, id: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("vestitel-pair-v1 confirm".utf8) + Data(id.utf8),
                                             using: SymmetricKey(data: key)))
    }

    static func sessionKeys(pairKey: Data, nonceI: Data, nonceR: Data) -> (initiatorToResponder: Data, responderToInitiator: Data) {
        let material = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairKey), salt: nonceI + nonceR,
                                              info: Data("vestitel-sync-v1".utf8), outputByteCount: 64)
            .withUnsafeBytes { Data($0) }
        return (Data(material.prefix(32)), Data(material.suffix(32)))
    }

    /// The nonce is the frame's counter within its direction of its
    /// connection: 4 zero bytes, then the counter as 8 bytes big-endian.
    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }

    /// `ciphertext ‖ tag`.
    static func seal(key: Data, counter: UInt64, _ plaintext: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: nonce(counter))
        return Data(box.ciphertext) + box.tag   // a fresh Data: the ciphertext can be a slice with its own indices
    }

    static func open(key: Data, counter: UInt64, _ sealed: Data) throws -> Data {
        guard sealed.count >= 16 else { throw PeerError(message: "The other device sent a damaged document.") }
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce(counter), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        } catch {
            throw PeerError(message: "The other device's document did not open. Pair the two again.")
        }
    }

    static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// The raw X coordinate of the agreed point.
    private static func sharedSecret(_ own: P256.KeyAgreement.PrivateKey, with theirs: Data) throws -> Data {
        do {
            let key = try P256.KeyAgreement.PublicKey(x963Representation: theirs)
            return try own.sharedSecretFromKeyAgreement(with: key).withUnsafeBytes { Data($0) }
        } catch {
            throw PeerError(message: "Pairing failed: the other device sent a key that is not valid.")
        }
    }

    // MARK: Control messages: a frame holding a JSON object with a string "t"

    private static func send(_ channel: PeerChannel, _ message: [String: Any]) async throws {
        try await channel.writeFrame(try JSONSerialization.data(withJSONObject: message))
    }

    private static func parse(_ frame: Data) throws -> [String: Any] {
        guard let message = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any] else {
            throw PeerError(message: "The other device sent an unreadable message.")
        }
        return message
    }

    private static func receive(_ channel: PeerChannel, expecting type: String) async throws -> [String: Any] {
        let message = try parse(try await channel.readFrame(limit: maxControlFrame))
        let got = message["t"] as? String
        if got == "error" { throw error(for: message["code"] as? String) }
        guard got == type else { throw PeerError(message: "The other device answered out of turn.") }
        return message
    }

    private static func string(_ message: [String: Any], _ key: String) -> String? { message[key] as? String }

    private static func bytes(_ message: [String: Any], _ key: String) throws -> Data {
        guard let text = message[key] as? String else { throw PeerError(message: "The other device sent an incomplete message.") }
        guard let data = Data(base64Encoded: text) else { throw PeerError(message: "The other device sent an unreadable message.") }
        return data
    }

    private static func error(for code: String?) -> PeerError {
        let message: String
        switch code {
        case "unpaired": message = "The other device no longer has this one paired. Pair them again."
        case "cancelled": message = "Pairing was cancelled on the other device."
        case "pairing-closed": message = "The other device is not accepting new devices right now. Open its sync settings and try again."
        case "version": message = "The other device runs a version of Vestitel this one cannot sync with."
        default: message = "The other device refused the connection."
        }
        return PeerError(message: message, code: code)
    }

    private static func sendError(_ channel: PeerChannel, _ code: String) async {
        try? await send(channel, ["t": "error", "code": code])   // closing anyway
    }

    // MARK: Pairing

    /// The last step, the same for both roles: the user compares the code,
    /// and each device proves to the other that it derived the same key.
    private static func confirm(_ channel: PeerChannel, me: PeerIdentity, peer: PeerIdentity, key: Data, code: String,
                                ask: (PeerIdentity, String) async -> Bool) async throws -> PairedPeer {
        guard await ask(peer, code) else {
            await sendError(channel, "cancelled")
            throw PeerError(message: "Pairing cancelled.", code: "cancelled-here")
        }
        try await send(channel, ["t": "pair4", "confirm": confirmation(key: key, id: me.id).base64EncodedString()])
        let theirs = try bytes(try await receive(channel, expecting: "pair4"), "confirm")
        guard constantTimeEquals(theirs, confirmation(key: key, id: peer.id)) else {
            throw PeerError(message: "Pairing failed: the two devices did not arrive at the same key.")
        }
        return PairedPeer(identity: peer, key: key)
    }

    /// Pair with the device at the other end, as the one who asked. `ask`
    /// shows the code and returns the user's answer.
    static func pair(over channel: PeerChannel, as me: PeerIdentity,
                     ask: (PeerIdentity, String) async -> Bool) async throws -> PairedPeer {
        channel.setReadTimeout(pairingTimeout)
        let keys = P256.KeyAgreement.PrivateKey()
        let pubI = keys.publicKey.x963Representation
        let nonceI = randomBytes(32)
        // the commitment: our key is fixed before we see theirs, so neither
        // side can steer the code
        try await send(channel, ["t": "pair1", "v": version, "id": me.id, "name": me.name,
                                 "commit": commitment(pub: pubI, nonce: nonceI).base64EncodedString()])
        let reply = try await receive(channel, expecting: "pair2")
        guard let peerID = string(reply, "id") else { throw PeerError(message: "The other device did not say who it is.") }
        let peer = PeerIdentity(id: peerID, name: string(reply, "name") ?? "Device")
        guard peer.id != me.id else { throw PeerError(message: "That is this device.") }
        let pubR = try bytes(reply, "pub")
        let nonceR = try bytes(reply, "nonce")
        try await send(channel, ["t": "pair3", "pub": pubI.base64EncodedString(), "nonce": nonceI.base64EncodedString()])
        let shared = try sharedSecret(keys, with: pubR)
        let hash = transcript(initiator: me.id, responder: peer.id, pubI: pubI, pubR: pubR, nonceI: nonceI, nonceR: nonceR)
        return try await confirm(channel, me: me, peer: peer, key: pairingKey(shared: shared, transcript: hash),
                                 code: code(hash), ask: ask)
    }

    private static func answerPairing(_ first: [String: Any], over channel: PeerChannel, as me: PeerIdentity,
                                      handler: Handler) async throws -> PairedPeer {
        guard let peerID = string(first, "id") else { throw PeerError(message: "The other device did not say who it is.") }
        let peer = PeerIdentity(id: peerID, name: string(first, "name") ?? "Device")
        guard peer.id != me.id else { throw PeerError(message: "That is this device.") }
        guard await handler.acceptsPairing() else {
            await sendError(channel, "pairing-closed")
            throw PeerError(message: "A pairing request arrived while pairing is closed.", code: "pairing-closed")
        }
        channel.setReadTimeout(pairingTimeout)
        let commit = try bytes(first, "commit")
        let keys = P256.KeyAgreement.PrivateKey()
        let pubR = keys.publicKey.x963Representation
        let nonceR = randomBytes(32)
        try await send(channel, ["t": "pair2", "id": me.id, "name": me.name,
                                 "pub": pubR.base64EncodedString(), "nonce": nonceR.base64EncodedString()])
        let reveal = try await receive(channel, expecting: "pair3")
        let pubI = try bytes(reveal, "pub")
        let nonceI = try bytes(reveal, "nonce")
        guard constantTimeEquals(commit, commitment(pub: pubI, nonce: nonceI)) else {
            throw PeerError(message: "Pairing failed: the other device changed its key midway.")
        }
        let shared = try sharedSecret(keys, with: pubI)
        let hash = transcript(initiator: peer.id, responder: me.id, pubI: pubI, pubR: pubR, nonceI: nonceI, nonceR: nonceR)
        return try await confirm(channel, me: me, peer: peer, key: pairingKey(shared: shared, transcript: hash),
                                 code: code(hash), ask: handler.confirmPairing)
    }

    // MARK: Sync

    /// Exchange documents with the device at the other end, as the one who
    /// connected. `keyFor` looks the answering device up among the paired
    /// ones; `document` is this device's sync document as written to a sync
    /// folder (gzip JSON). Returns the other device's.
    static func sync(over channel: PeerChannel, as me: PeerIdentity, keyFor: (String) -> Data?,
                     document: Data, expectedPeer: String? = nil) async throws -> (peerID: String, document: Data) {
        channel.setReadTimeout(syncTimeout)
        let nonceI = randomBytes(32)
        try await send(channel, ["t": "hello", "v": version, "id": me.id, "nonce": nonceI.base64EncodedString()])
        let reply = try await receive(channel, expecting: "hello")
        guard let peerID = string(reply, "id") else { throw PeerError(message: "The other device did not say who it is.") }
        if let expectedPeer, peerID != expectedPeer {
            throw PeerError(message: "A different device answered at that address.", code: "wrong-device")
        }
        guard let pairKey = keyFor(peerID) else { throw PeerError(message: "That device is not paired with this one.") }
        let keys = sessionKeys(pairKey: pairKey, nonceI: nonceI, nonceR: try bytes(reply, "nonce"))
        try await channel.writeFrame(try seal(key: keys.initiatorToResponder, counter: 0, document))
        return (peerID, try open(key: keys.responderToInitiator, counter: 0, try await channel.readFrame(limit: maxFrame)))
    }

    /// What the answering side needs from the app.
    struct Handler {
        /// The key shared with a paired device, nil for a stranger.
        var keyFor: (String) async -> Data?
        /// Whether a pairing request may be shown to the user right now.
        var acceptsPairing: () async -> Bool
        /// Show the code and return the user's answer.
        var confirmPairing: (PeerIdentity, String) async -> Bool
        var paired: (PairedPeer) async -> Void
        /// A pairing this side was answering ended without a key.
        var pairingFailed: (PeerError) async -> Void
        /// Take the other device's document, return this device's.
        var exchange: (String, Data) async throws -> Data
    }

    /// Answer one connection: a pairing request or a sync, whichever the
    /// first message says. Returns quietly when the peer was served.
    static func serve(over channel: PeerChannel, as me: PeerIdentity, handler: Handler) async throws {
        channel.setReadTimeout(syncTimeout)
        let first = try parse(try await channel.readFrame(limit: maxControlFrame))
        guard (first["v"] as? Int) == version else {
            await sendError(channel, "version")
            throw PeerError(message: "A device with another protocol version connected.", code: "version")
        }
        switch string(first, "t") {
        case "pair1":
            let paired: PairedPeer
            do {
                paired = try await answerPairing(first, over: channel, as: me, handler: handler)
            } catch {
                // the code may still be on screen here: take it down
                await handler.pairingFailed(error as? PeerError ?? PeerError(message: "The connection was lost while pairing."))
                throw error
            }
            await handler.paired(paired)
        case "hello":
            guard let peerID = string(first, "id") else { throw PeerError(message: "The other device did not say who it is.") }
            guard let pairKey = await handler.keyFor(peerID) else {
                await sendError(channel, "unpaired")
                throw PeerError(message: "An unpaired device tried to sync.", code: "unpaired")
            }
            let nonceI = try bytes(first, "nonce")
            let nonceR = randomBytes(32)
            try await send(channel, ["t": "hello", "id": me.id, "nonce": nonceR.base64EncodedString()])
            let keys = sessionKeys(pairKey: pairKey, nonceI: nonceI, nonceR: nonceR)
            let theirs = try open(key: keys.initiatorToResponder, counter: 0, try await channel.readFrame(limit: maxFrame))
            let ours = try await handler.exchange(peerID, theirs)
            try await channel.writeFrame(try seal(key: keys.responderToInitiator, counter: 0, ours))
        default:
            throw PeerError(message: "The other device opened with something unexpected.")
        }
    }
}
