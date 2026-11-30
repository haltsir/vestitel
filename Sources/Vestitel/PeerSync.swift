import Foundation
import Network
import CryptoKit

// Peer-to-peer sync: paired devices on one network exchange their sync
// documents directly (PeerProtocol.swift) and merge them with the rules of
// SyncEngine.swift. No server, no primary device, no shared folder. Every
// exchange carries a device's whole merged state, so what a phone learned
// from one Mac it passes on to the next: any running app relays for the
// others. A Mac may run folder sync and peer sync at once; both feed the
// same merge.

/// A device this one is paired with. Kept in its own file (`peers.json`,
/// 0600, next to state.json): the key must never ride along in state.json,
/// which is exported and mirrored by sync.
struct PeerRecord: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    /// The shared key from pairing, base64.
    var key: String
    /// Where it last answered, or the address typed by hand: tried when
    /// discovery cannot see it (another subnet, a VPN).
    var host: String? = nil
    var port: Int? = nil
    var lastSyncedAt: Date? = nil
    /// Where it says it can be reached from outside its own network (the
    /// `endpoints` of its last document), best first; replaced with every
    /// exchange.
    var endpoints: [PeerEndpoint]? = nil
}

/// A Vestitel seen on the network through Bonjour.
struct NearbyPeer: Identifiable, Equatable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
}

/// The code both users compare, and the question behind it.
struct PairingPrompt: Identifiable, Equatable {
    let id = UUID()
    let peer: PeerIdentity
    let code: String
    /// The user here has said yes; waiting for the other device.
    var confirmed = false
}

// MARK: - The socket

/// "Has this continuation been resumed": true exactly once. Confined to
/// the socket's queue.
private final class Once: @unchecked Sendable {
    private var taken = false
    func take() -> Bool {
        if taken { return false }
        taken = true
        return true
    }
}

/// One TCP connection, speaking frames: a 4-byte big-endian length, then
/// that many bytes.
final class PeerSocket: PeerChannel {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "vestitel.peer.socket")
    private var readTimeout: TimeInterval = PeerProtocol.syncTimeout

    init(_ connection: NWConnection) { self.connection = connection }

    convenience init(to endpoint: NWEndpoint) {
        self.init(NWConnection(to: endpoint, using: .tcp))
    }

    /// Open the connection (or take up an accepted one) and wait until it
    /// can carry data.
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()   // touched on `queue` only
            let unreachable = PeerError(message: "Not reachable right now.", code: "unreachable")
            connection.stateUpdateHandler = { [connection] state in
                switch state {
                case .ready:
                    guard once.take() else { return }
                    continuation.resume()
                case .failed, .cancelled:
                    guard once.take() else { return }
                    connection.cancel()
                    continuation.resume(throwing: unreachable)
                default:
                    break   // .waiting: the timeout below decides
                }
            }
            queue.asyncAfter(deadline: .now() + PeerProtocol.connectTimeout) { [connection] in
                guard once.take() else { return }
                connection.cancel()
                continuation.resume(throwing: unreachable)
            }
            connection.start(queue: queue)
        }
    }

    func close() { connection.cancel() }

    func setReadTimeout(_ seconds: TimeInterval) { readTimeout = seconds }

    /// Where the other end actually is, to find it again without discovery.
    var remoteAddress: (host: String, port: Int)? {
        guard case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint else { return nil }
        return ("\(host)", Int(port.rawValue))
    }

    private func read(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        let timeout = readTimeout
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()   // touched on `queue` only
            let closed = PeerError(message: "The other device closed the connection.")
            queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                guard once.take() else { return }
                connection.cancel()
                continuation.resume(throwing: PeerError(message: "The other device stopped answering."))
            }
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                guard once.take() else { return }
                if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: closed)
                }
            }
        }
    }

    func readFrame(limit: Int) async throws -> Data {
        let header = try await read(4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length <= limit else {
            connection.cancel()
            throw PeerError(message: "The other device sent an oversized message.")
        }
        return try await read(length)
    }

    func writeFrame(_ frame: Data) async throws {
        var bytes = Data()
        withUnsafeBytes(of: UInt32(frame.count).bigEndian) { bytes.append(contentsOf: $0) }
        bytes.append(frame)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if error != nil {
                    continuation.resume(throwing: PeerError(message: "The other device closed the connection."))
                } else {
                    continuation.resume()
                }
            })
        }
    }
}

// MARK: - Listening and discovery

/// Accepts connections from other Vestitels and advertises this one through
/// Bonjour (`_vestitel._tcp`, TXT `id` + `v`). Takes the preferred port when
/// it is free, any port otherwise.
final class PeerListener: @unchecked Sendable {
    private var listener: NWListener?
    private let identity: PeerIdentity
    private let handler: PeerProtocol.Handler
    private let onPort: (UInt16?) -> Void
    private let queue = DispatchQueue(label: "vestitel.peer.listener")
    private var closed = false
    /// Connections being served; touched on `queue` only.
    private var serving = 0
    /// More than a household's devices at once is a scanner.
    static let maxConnections = 8

    init(identity: PeerIdentity, handler: PeerProtocol.Handler, onPort: @escaping (UInt16?) -> Void) {
        self.identity = identity
        self.handler = handler
        self.onPort = onPort
        queue.async { self.open(preferred: true) }
    }

    private func open(preferred: Bool) {
        guard !closed else { return }
        let port: NWEndpoint.Port = preferred ? NWEndpoint.Port(rawValue: PeerProtocol.defaultPort)! : .any
        guard let listener = try? NWListener(using: .tcp, on: port) else {
            if preferred { open(preferred: false) } else { onPort(nil) }
            return
        }
        listener.service = NWListener.Service(
            name: identity.name, type: PeerProtocol.serviceType,
            txtRecord: NWTXTRecord(["id": identity.id, "v": String(PeerProtocol.version)])
        )
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            switch state {
            case .ready:
                self.onPort(listener.port?.rawValue)
            case .failed:
                // the preferred port is taken (a second instance): any free one
                listener.cancel()
                self.listener = nil
                if preferred { self.open(preferred: false) } else { self.onPort(nil) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self, identity, handler, queue] connection in
            guard let self, self.serving < Self.maxConnections else {
                connection.cancel()
                return
            }
            self.serving += 1
            let socket = PeerSocket(connection)
            Task {
                defer {
                    socket.close()
                    queue.async { self.serving -= 1 }
                }
                guard (try? await socket.start()) != nil else { return }
                try? await PeerProtocol.serve(over: socket, as: identity, handler: handler)
            }
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    func close() {
        queue.async {
            self.closed = true
            self.listener?.cancel()
            self.listener = nil
        }
    }
}

/// Watches the network for other Vestitels.
final class PeerBrowser {
    private let browser: NWBrowser

    init(onChange: @escaping ([NearbyPeer]) -> Void) {
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: PeerProtocol.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { results, _ in
            var found: [String: NearbyPeer] = [:]
            for result in results {
                guard case .service(let name, _, _, _) = result.endpoint,
                      case .bonjour(let txt) = result.metadata,
                      let id = txt["id"], !id.isEmpty else { continue }
                found[id] = NearbyPeer(id: id, name: name, endpoint: result.endpoint)
            }
            onChange(found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
        browser.start(queue: DispatchQueue(label: "vestitel.peer.browser"))
    }

    func close() { browser.cancel() }
}

// MARK: - The store side

extension AppStore {

    /// The name this Mac shows to other devices (and writes into sync
    /// documents). Resolved once: `Host.current()` can be slow.
    static let machineName: String = Host.current().localizedName ?? "Mac"

    var peerIdentity: PeerIdentity { PeerIdentity(id: machineID, name: Self.machineName) }

    static var peersURL: URL { stateDirectory.appendingPathComponent("peers.json") }

    static func loadPeers() -> [PeerRecord] {
        guard let data = try? Data(contentsOf: peersURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([PeerRecord].self, from: data)) ?? []
    }

    private func savePeers() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(peers) else { return }
        try? data.write(to: Self.peersURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.peersURL.path)
    }

    private func updatePeer(_ id: String, _ change: (inout PeerRecord) -> Void) {
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return }
        change(&peers[index])
        savePeers()
    }

    // MARK: Listening and discovery

    /// Start or stop listening to match `settings.peerSyncEnabled`. Called
    /// from settings.didSet (every settings mutation) and at launch, so it
    /// does nothing when the state already matches.
    func updatePeerSync() {
        let wanted = settings.peerSyncEnabled
        if wanted, peerListener == nil {
            peerListener = PeerListener(identity: peerIdentity, handler: peerHandler()) { [weak self] port in
                Task { @MainActor in
                    guard let self, self.peerListener != nil else { return }
                    self.peerListeningPort = port
                    if port == nil { self.peerMessage = "Couldn't start listening for other devices." }
                    self.outsideAccessSettingsChanged()
                }
            }
            peerBrowser = PeerBrowser { [weak self] found in
                Task { @MainActor in self?.nearbyPeersChanged(found) }
            }
        } else if !wanted, peerListener != nil {
            peerListener?.close()
            peerListener = nil
            peerBrowser?.close()
            peerBrowser = nil
            peerListeningPort = nil
            nearbyPeers = []
            peerMessage = nil
            answerPairing(false)
            peerPushTimer?.invalidate()
            peerPushTimer = nil
            peerPushRequestedAt = nil
        }
        outsideAccessSettingsChanged()
    }

    // MARK: Reaching this Mac from outside its network

    /// How often the port mapping is renewed and the outside address read
    /// again (the mapping is asked for `PortMapper.lifetime`).
    static let outsideAccessInterval: TimeInterval = 20 * 60

    private var outsideAccessWanted: Bool {
        settings.peerSyncEnabled && settings.peerOutsideAccess && peerListeningPort != nil
    }

    /// Called on every settings mutation and listener change; acts only
    /// when what the mapping depends on changed.
    func outsideAccessSettingsChanged() {
        let key = "\(outsideAccessWanted)|\(settings.peerOutsideAddress)|\(peerListeningPort ?? 0)"
        guard key != peerOutsideApplied else { return }
        peerOutsideApplied = key
        Task { await refreshOutsideAccess() }
    }

    /// From the sweep tick: renew the mapping and re-read the address now
    /// and then (the mapping expires, the address changes), sooner after a
    /// first miss.
    func refreshOutsideAccessIfDue() {
        guard outsideAccessWanted else { return }
        let interval = peerOutsideFailures == 1 ? 60 : Self.outsideAccessInterval
        if let checked = peerOutsideCheckedAt, Date().timeIntervalSince(checked) < interval { return }
        Task { await refreshOutsideAccess() }
    }

    private func announce(_ endpoints: [PeerEndpoint]) {
        guard endpoints != peerAnnouncedEndpoints else { return }
        peerAnnouncedEndpoints = endpoints
        // the document changed: paired devices in reach learn of it now
        schedulePeerPush()
    }

    /// Get the port forwarded, learn the outside address from the router,
    /// and decide what to announce. Nothing is announced when the router
    /// would not map a port or its own address is private (carrier-grade
    /// NAT), unless the user typed an address: that is announced as it is.
    func refreshOutsideAccess() async {
        if peerOutsideInFlight {
            peerOutsideQueued = true
            return
        }
        peerOutsideInFlight = true
        defer {
            peerOutsideInFlight = false
            if peerOutsideQueued {
                peerOutsideQueued = false
                Task { await self.refreshOutsideAccess() }
            }
        }
        guard outsideAccessWanted, let port = peerListeningPort else {
            announce([])
            peerOutsideStatus = nil
            peerOutsideFailures = 0
            peerOutsideCheckedAt = nil
            if let mapping = peerPortMapping {
                peerPortMapping = nil
                await PortMapper.unmap(mapping)
            }
            return
        }
        peerOutsideCheckedAt = Date()
        let mapping = await PortMapper.map(port: port)
        // switched off or changed while the router was being asked: the
        // queued pass (outsideAccessSettingsChanged) sorts it out
        if let mapping { peerPortMapping = mapping }
        guard outsideAccessWanted, peerListeningPort == port else {
            peerOutsideQueued = true
            return
        }
        let typed = Self.hostAndPort(settings.peerOutsideAddress)
        if let mapping {
            peerOutsideFailures = 0
            if let typed {
                let outside = PeerEndpoint(host: typed.host, port: Int(typed.port ?? mapping.externalPort))
                announce([outside])
                peerOutsideStatus = "Paired devices are told to call \(outside.host):\(outside.port). This Mac's router forwards its port \(mapping.externalPort) here."
            } else if PortMapper.isPrivate(mapping.address) {
                announce([])
                peerOutsideStatus = "Not reachable by itself: the router's own outside address (\(mapping.address)) is a private one, so another router, or an address your provider shares between customers, sits in front of it. If that outer router can forward TCP port \(mapping.externalPort) to this one, enter your public address below."
            } else {
                announce([PeerEndpoint(host: mapping.address, port: Int(mapping.externalPort))])
                peerOutsideStatus = "Reachable at \(mapping.address):\(mapping.externalPort). The router forwards the port, and paired devices are told the address."
            }
        } else {
            peerOutsideFailures += 1
            if let typed {
                let outside = PeerEndpoint(host: typed.host, port: Int(typed.port ?? port))
                announce([outside])
                peerOutsideStatus = "Paired devices are told to call \(outside.host):\(outside.port). The router did not forward the port by itself (that needs NAT-PMP or UPnP switched on in it), so forward TCP port \(outside.port) to port \(port) of this Mac by hand."
            } else if peerOutsideFailures >= 2 || peerAnnouncedEndpoints.isEmpty {
                // one miss keeps the address already announced: a router busy
                // for a moment should not make the phone forget where home is
                peerPortMapping = nil
                announce([])
                peerOutsideStatus = "Not reachable: the router did not agree to forward a port (that needs NAT-PMP or UPnP switched on in it). Or forward TCP port \(port) to this Mac by hand and enter your outside address below."
            }
        }
    }

    /// "host" or "host:port"; nil when it makes no sense.
    nonisolated static func hostAndPort(_ text: String) -> (host: String, port: UInt16?)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        // a single colon separates a port; more than one is a bare IPv6 address
        if let colon = trimmed.lastIndex(of: ":"), trimmed.filter({ $0 == ":" }).count == 1 {
            guard let port = UInt16(trimmed[trimmed.index(after: colon)...]), port > 0, colon != trimmed.startIndex else { return nil }
            return (String(trimmed[..<colon]), port)
        }
        return (trimmed, nil)
    }

    private func nearbyPeersChanged(_ found: [NearbyPeer]) {
        guard peerBrowser != nil else { return }
        let others = found.filter { $0.id != machineID }
        let arrived = others.contains { candidate in
            !nearbyPeers.contains { $0.id == candidate.id } && peers.contains { $0.id == candidate.id }
        }
        nearbyPeers = others
        // a paired device just came into view: that is the moment to talk
        if arrived { Task { await syncPeers(force: true) } }
    }

    /// A pairing request may be shown only while the user can see it: the
    /// popover open on Settings, with no other pairing in progress.
    var acceptsPairing: Bool {
        settings.peerSyncEnabled && popoverOpen && peerSettingsVisible && pairingPrompt == nil
    }

    /// What the listener asks of the store.
    private func peerHandler() -> PeerProtocol.Handler {
        PeerProtocol.Handler(
            keyFor: { [weak self] id in self?.peerKey(id) },
            acceptsPairing: { [weak self] in self?.acceptsPairing ?? false },
            confirmPairing: { [weak self] peer, code in await self?.askUser(peer: peer, code: code) ?? false },
            paired: { [weak self] peer in
                self?.rememberPeer(peer, host: nil, port: nil)
                self?.endPairingPrompt()
            },
            pairingFailed: { [weak self] error in self?.answeredPairingFailed(error) },
            exchange: { [weak self] peerID, theirs in
                guard let self else { throw PeerError(message: "Vestitel is quitting.") }
                return try self.answerExchange(peerID: peerID, theirs: theirs)
            }
        )
    }

    private func peerKey(_ id: String) -> Data? {
        peers.first { $0.id == id }.flatMap { Data(base64Encoded: $0.key) }
    }

    private func endPairingPrompt() { pairingPrompt = nil }

    private func answeredPairingFailed(_ error: PeerError) {
        guard pairingPrompt != nil else { return }
        pairingPrompt = nil
        // our own "no" needs no telling
        if error.code != "cancelled-here" { peerMessage = error.message }
    }

    /// The answering half of a sync: merge first, so what goes back is
    /// everything this Mac knows, the caller's own news included; one
    /// exchange leaves both level.
    private func answerExchange(peerID: String, theirs data: Data) throws -> Data {
        guard let theirs = Self.decodeSyncDocument(data) else {
            throw PeerError(message: "The other device sent an unreadable document.")
        }
        mergeRemoteDocuments([theirs])
        guard let ours = encodedSyncDocument() else { throw PeerError(message: "Couldn't prepare this Mac's document.") }
        peerSyncedDigest[peerID] = ours.digest
        peerStatus[peerID] = nil
        updatePeer(peerID) {
            $0.lastSyncedAt = Date()
            if theirs.machineID == peerID { $0.endpoints = theirs.endpoints }
        }
        return ours.stamped
    }

    /// This Mac's document twice over: the digest of its content
    /// (`updatedAt` at its placeholder, so equal content means equal
    /// digest) and the gzip to send, stamped now.
    private func encodedSyncDocument() -> (digest: Data, stamped: Data)? {
        var doc = buildSyncDocument()
        // only ever in a document sent to a paired device, never in the folder's
        doc.endpoints = peerAnnouncedEndpoints.isEmpty ? nil : peerAnnouncedEndpoints
        let encoder = Self.syncEncoder()
        guard let payload = try? encoder.encode(doc) else { return nil }
        doc.updatedAt = Date()
        guard let json = try? encoder.encode(doc), let gz = Gzip.compress(json) else { return nil }
        return (Data(SHA256.hash(data: payload)), gz)
    }

    // MARK: Pairing

    /// Show the code and wait for the user's answer; gives up shortly
    /// before the connection would.
    private func askUser(peer: PeerIdentity, code: String) async -> Bool {
        guard pairingPrompt == nil else { return false }
        let prompt = PairingPrompt(peer: peer, code: code)
        pairingPrompt = prompt
        let giveUp = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((PeerProtocol.pairingTimeout - 10) * 1_000_000_000))
            guard !Task.isCancelled, let self, self.pairingPrompt?.id == prompt.id else { return }
            self.answerPairing(false)
        }
        let answer = await withCheckedContinuation { pairingContinuation = $0 }
        giveUp.cancel()
        return answer
    }

    /// The user's answer to the code on screen.
    func answerPairing(_ matches: Bool) {
        guard let continuation = pairingContinuation else {
            if !matches { pairingPrompt = nil }
            return
        }
        pairingContinuation = nil
        if matches { pairingPrompt?.confirmed = true } else { pairingPrompt = nil }
        continuation.resume(returning: matches)
    }

    private func rememberPeer(_ peer: PairedPeer, host: String?, port: Int?) {
        // pairing again (this time perhaps as the one who was asked) keeps
        // the address the device was last reached at
        let known = peers.first { $0.id == peer.identity.id }
        let record = PeerRecord(id: peer.identity.id, name: peer.identity.name, key: peer.key.base64EncodedString(),
                                host: host ?? known?.host, port: port ?? known?.port)
        peers.removeAll { $0.id == record.id }
        peers.append(record)
        peerSyncedDigest[record.id] = nil
        peerStatus[record.id] = nil
        peerMessage = nil
        savePeers()
    }

    /// Pair with the Vestitel at an endpoint (a discovered device, or an
    /// address typed by hand). Both screens show a code; the pairing stands
    /// once both users have said the codes match.
    func pair(with endpoint: NWEndpoint) async {
        guard !peerPairingBusy else { return }
        peerPairingBusy = true
        peerMessage = nil
        defer { peerPairingBusy = false }
        let socket = PeerSocket(to: endpoint)
        defer { socket.close() }
        do {
            do { try await socket.start() } catch { throw PeerError(message: "Couldn't reach a Vestitel there.") }
            let address = socket.remoteAddress
            let paired = try await PeerProtocol.pair(over: socket, as: peerIdentity) { [weak self] peer, code in
                await self?.askUser(peer: peer, code: code) ?? false
            }
            pairingPrompt = nil
            rememberPeer(paired, host: address?.host, port: address?.port)
            Task { await syncPeers(force: true) }
        } catch {
            pairingPrompt = nil
            let failure = error as? PeerError
            if failure?.code != "cancelled-here" { peerMessage = failure?.message ?? "Pairing failed." }
        }
    }

    /// "host" or "host:port" as typed by hand; nil when it makes no sense.
    nonisolated static func peerEndpoint(from text: String) -> NWEndpoint? {
        guard let typed = hostAndPort(text),
              let port = NWEndpoint.Port(rawValue: typed.port ?? PeerProtocol.defaultPort) else { return nil }
        return .hostPort(host: NWEndpoint.Host(typed.host), port: port)
    }

    func forgetPeer(_ id: String) {
        peers.removeAll { $0.id == id }
        peerSyncedDigest[id] = nil
        peerStatus[id] = nil
        savePeers()
    }

    // MARK: Syncing

    /// Exchange documents with every paired device that can be reached.
    /// `force` asks even when nothing changed here (the other side may have
    /// news: launch, a refresh, the popover opening, Sync Now); without it
    /// only devices that have not seen this Mac's current state are called
    /// (a local change).
    func syncPeers(force: Bool) async {
        guard settings.peerSyncEnabled, !peers.isEmpty else { return }
        if peerSyncInFlight {
            peerSyncQueued = force ? 2 : max(peerSyncQueued, 1)
            return
        }
        peerSyncInFlight = true
        defer {
            peerSyncInFlight = false
            let queued = peerSyncQueued
            peerSyncQueued = 0
            if queued > 0 { Task { await self.syncPeers(force: queued == 2) } }
        }
        for peer in peers {
            guard peers.contains(where: { $0.id == peer.id }) else { continue }   // forgotten meanwhile
            let addresses = peerAddresses(for: peer)
            guard !addresses.isEmpty, let ours = encodedSyncDocument(), let key = Data(base64Encoded: peer.key) else { continue }
            if !force, ours.digest == peerSyncedDigest[peer.id] { continue }   // it already has everything
            var status: String? = nil
            for address in addresses {
                let socket = PeerSocket(to: address.endpoint)
                do {
                    defer { socket.close() }
                    try await socket.start()
                    let reached = socket.remoteAddress
                    let answer = try await PeerProtocol.sync(over: socket, as: peerIdentity,
                                                             keyFor: { $0 == peer.id ? key : nil },
                                                             document: ours.stamped, expectedPeer: peer.id)
                    guard let theirs = Self.decodeSyncDocument(answer.document) else {
                        throw PeerError(message: "\(peer.name) sent an unreadable document.")
                    }
                    mergeRemoteDocuments([theirs])
                    // both sides now hold the same state: remember it, so the
                    // save this merge may have caused does not call the same
                    // device again
                    peerSyncedDigest[peer.id] = encodedSyncDocument()?.digest
                    updatePeer(peer.id) {
                        // an announced outside address never replaces where
                        // the device last answered on a shared network
                        if address.shared {
                            $0.host = reached?.host ?? $0.host
                            $0.port = reached?.port ?? $0.port
                        }
                        $0.lastSyncedAt = Date()
                        if theirs.machineID == peer.id { $0.endpoints = theirs.endpoints }
                    }
                    status = nil
                    break
                } catch {
                    let failure = error as? PeerError
                    // a phone asleep or a Mac switched off is the normal
                    // case, and whoever answers at a stale address is simply
                    // not the device: neither is something to flag, and the
                    // next address is tried
                    if failure?.code != "unreachable", failure?.code != "wrong-device" {
                        status = failure?.message ?? "Sync failed."
                    }
                }
            }
            peerStatus[peer.id] = status
        }
    }

    /// Where to call a paired device, in order: where discovery sees it
    /// right now and nothing else when it is in view; otherwise where it
    /// last answered (or was typed), then the outside addresses it announced.
    /// `shared` marks an address on a network both are on.
    func peerAddresses(for peer: PeerRecord) -> [(endpoint: NWEndpoint, shared: Bool)] {
        if let seen = nearbyPeers.first(where: { $0.id == peer.id }) { return [(seen.endpoint, true)] }
        var addresses: [(endpoint: NWEndpoint, shared: Bool)] = []
        var known: Set<String> = []
        func add(_ host: String, _ port: Int, shared: Bool) {
            guard !host.isEmpty, let endpointPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)),
                  known.insert("\(host)|\(port)").inserted else { return }
            addresses.append((.hostPort(host: NWEndpoint.Host(host), port: endpointPort), shared))
        }
        if let host = peer.host { add(host, peer.port ?? Int(PeerProtocol.defaultPort), shared: true) }
        for outside in peer.endpoints ?? [] { add(outside.host, outside.port, shared: false) }
        return addresses
    }

    /// Ask for a push to the paired devices soon after a local change:
    /// trailing 3 s, at most 20 s after the first change of a burst (the
    /// sync-folder write's rhythm). Called from save().
    func schedulePeerPush() {
        guard settings.peerSyncEnabled, !peers.isEmpty else { return }
        let now = Date()
        let first = peerPushRequestedAt ?? now
        peerPushRequestedAt = first
        peerPushTimer?.invalidate()
        let fireAt = min(now.addingTimeInterval(Self.syncWriteDebounce), first.addingTimeInterval(Self.syncWriteMaxDelay))
        let timer = Timer(fire: fireAt, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.peerPushTimer = nil
                self.peerPushRequestedAt = nil
                await self.syncPeers(force: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        peerPushTimer = timer
    }
}
