import Foundation

/// Asks the home router to forward a TCP port to this Mac and to say what
/// its outside address is, so a paired device on another network can call
/// (PeerSync.swift, "Reaching a device from outside its network" in the
/// peer-sync spec). Two dialects, tried in this order:
///
/// - **NAT-PMP** (RFC 6886): two UDP datagrams to the gateway's port 5351.
/// - **UPnP IGD**: an SSDP search for the gateway device, its description
///   XML over HTTP, then SOAP calls to its WAN connection service.
///
/// Nothing outside the local network is asked: the router reports its own
/// external address in the same conversation.
enum PortMapper {

    struct Mapping: Equatable {
        enum Method: Equatable {
            case natPMP(gateway: String)
            case upnp(control: URL, service: String)
        }
        /// The router's external address, as it reports it.
        var address: String
        var externalPort: UInt16
        var internalPort: UInt16
        var method: Method
    }

    /// How long the router is asked to keep the mapping; it is renewed well
    /// before (`AppStore.outsideAccessInterval`).
    static let lifetime: UInt32 = 7200

    private static let queue = DispatchQueue(label: "vestitel.portmapper")

    /// Map `port` (TCP) and learn the outside address; nil when the router
    /// speaks neither dialect or refuses.
    static func map(port: UInt16) async -> Mapping? {
        guard let gateway = await blocking({ defaultGateway() }) else { return nil }
        if let mapping = await blocking({ natPMPMap(gateway: gateway, port: port, lifetime: lifetime) }) { return mapping }
        return await upnpMap(gateway: gateway, port: port)
    }

    /// Take a mapping down (peer sync or outside access switched off).
    static func unmap(_ mapping: Mapping) async {
        switch mapping.method {
        case .natPMP(let gateway):
            // lifetime 0 with external port 0 deletes the mapping
            _ = await blocking {
                udpExchange(host: gateway, port: 5351,
                            payload: natPMPMapRequest(internalPort: mapping.internalPort, externalPort: 0, lifetime: 0),
                            attempts: 2) { bytes, _ in bytes.count >= 16 && bytes[1] == 130 }
            }
        case .upnp(let control, let service):
            _ = await soap(control, service: service, action: "DeletePortMapping", arguments: [
                ("NewRemoteHost", ""), ("NewExternalPort", String(mapping.externalPort)), ("NewProtocol", "TCP"),
            ])
        }
    }

    /// The same at quit, when nothing can be awaited: waits up to
    /// `timeout` and then lets the mapping expire by itself.
    static func unmapBeforeQuitting(_ mapping: Mapping, timeout: TimeInterval = 2) {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await unmap(mapping)
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
    }

    private static func blocking<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    // MARK: Addresses

    /// Addresses that are not reachable from the internet: the private
    /// ranges, carrier-grade NAT (100.64/10), loopback, link-local, and
    /// anything that is not a dotted IPv4 address.
    static func isPrivate(_ address: String) -> Bool {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return true }
        switch (a, b) {
        case (0, _), (10, _), (127, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (100, 64...127): return true
        case (169, 254): return true
        case (224...255, _): return true
        default: return false
        }
    }

    /// The default route's gateway, from `route -n get default`.
    static func defaultGateway() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/route")
        process.arguments = ["-n", "get", "default"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return gateway(inRouteOutput: String(decoding: data, as: UTF8.self))
    }

    static func gateway(inRouteOutput text: String) -> String? {
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("gateway:") else { continue }
            let value = trimmed.dropFirst("gateway:".count).trimmingCharacters(in: .whitespaces)
            // a dotted IPv4 address; a point-to-point link names an interface here
            return value.split(separator: ".").count == 4 && value.allSatisfy({ $0.isNumber || $0 == "." }) ? value : nil
        }
        return nil
    }

    // MARK: UDP

    private static func address(_ host: String, _ port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return nil }
        return addr
    }

    private static func text(of addr: sockaddr_in) -> String {
        var addr = addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buffer)
    }

    /// Send a datagram and wait for an answer `accept` takes, resending
    /// with a doubling wait (0.3 s, 0.6 s…). Returns the accepted answer.
    private static func udpExchange(host: String, port: UInt16, payload: [UInt8], attempts: Int,
                                    collectFor: TimeInterval? = nil,
                                    accept: ([UInt8], String) -> Bool) -> [UInt8]? {
        guard var destination = address(host, port) else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var wait = collectFor ?? 0.3
        for _ in 0..<attempts {
            let sent = withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, payload, payload.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard sent == payload.count else { return nil }
            let deadline = Date().addingTimeInterval(wait)
            while true {
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { break }
                var timeout = timeval(tv_sec: Int(left), tv_usec: Int32((left - floor(left)) * 1_000_000))
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                var buffer = [UInt8](repeating: 0, count: 2048)
                var from = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
                }
                guard count > 0 else { break }
                let answer = Array(buffer.prefix(count))
                if accept(answer, text(of: from)) { return answer }
            }
            wait *= 2
        }
        return nil
    }

    /// This Mac's address on the network the gateway is on: what a UDP
    /// socket "connected" to the gateway would send from (no packet is sent).
    static func localAddress(toward gateway: String) -> String? {
        guard var destination = address(gateway, 9) else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let connected = withUnsafePointer(to: &destination) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return named == 0 ? text(of: local) : nil
    }

    // MARK: NAT-PMP

    static let natPMPAddressRequest: [UInt8] = [0, 0]

    /// Version 0, opcode 128, result, seconds since the router started,
    /// then the external IPv4 address.
    static func natPMPAddress(in answer: [UInt8]) -> String? {
        guard answer.count >= 12, answer[0] == 0, answer[1] == 128, answer[2] == 0, answer[3] == 0 else { return nil }
        return answer[8..<12].map(String.init).joined(separator: ".")
    }

    /// Opcode 2 maps TCP: reserved, internal port, suggested external port,
    /// lifetime in seconds.
    static func natPMPMapRequest(internalPort: UInt16, externalPort: UInt16, lifetime: UInt32) -> [UInt8] {
        [0, 2, 0, 0,
         UInt8(internalPort >> 8), UInt8(internalPort & 0xFF),
         UInt8(externalPort >> 8), UInt8(externalPort & 0xFF),
         UInt8(lifetime >> 24), UInt8((lifetime >> 16) & 0xFF), UInt8((lifetime >> 8) & 0xFF), UInt8(lifetime & 0xFF)]
    }

    /// Opcode 130: result, seconds, internal port, mapped external port,
    /// lifetime granted. Returns the external port.
    static func natPMPMappedPort(in answer: [UInt8], internalPort: UInt16) -> UInt16? {
        guard answer.count >= 16, answer[0] == 0, answer[1] == 130, answer[2] == 0, answer[3] == 0,
              (UInt16(answer[8]) << 8 | UInt16(answer[9])) == internalPort else { return nil }
        let granted = answer[12..<16].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let external = UInt16(answer[10]) << 8 | UInt16(answer[11])
        return granted > 0 && external > 0 ? external : nil
    }

    private static func natPMPMap(gateway: String, port: UInt16, lifetime: UInt32) -> Mapping? {
        // only the gateway's own answers count
        guard let addressAnswer = udpExchange(host: gateway, port: 5351, payload: natPMPAddressRequest, attempts: 3,
                                              accept: { bytes, from in from == gateway && bytes.count >= 4 && bytes[1] == 128 }),
              let external = natPMPAddress(in: addressAnswer),
              let mapAnswer = udpExchange(host: gateway, port: 5351,
                                          payload: natPMPMapRequest(internalPort: port, externalPort: port, lifetime: lifetime),
                                          attempts: 3,
                                          accept: { bytes, from in from == gateway && bytes.count >= 4 && bytes[1] == 130 }),
              let mapped = natPMPMappedPort(in: mapAnswer, internalPort: port) else { return nil }
        return Mapping(address: external, externalPort: mapped, internalPort: port, method: .natPMP(gateway: gateway))
    }

    // MARK: UPnP IGD

    static let ssdpSearch = Array("""
        M-SEARCH * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        MAN: "ssdp:discover"\r
        MX: 2\r
        ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r
        \r

        """.utf8)

    /// The LOCATION header of an SSDP answer: where the device describes itself.
    static func ssdpLocation(in answer: String) -> URL? {
        for line in answer.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == "location" else { continue }
            return URL(string: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// The services that can map ports, in order of preference.
    static let wanServices = [
        "urn:schemas-upnp-org:service:WANIPConnection:2",
        "urn:schemas-upnp-org:service:WANIPConnection:1",
        "urn:schemas-upnp-org:service:WANPPPConnection:1",
    ]

    /// Reads a device description for its WAN connection service and that
    /// service's control URL (relative to URLBase, or to the description).
    final class DescriptionParser: NSObject, XMLParserDelegate {
        private var text = ""
        private var serviceType = ""
        private var controlURL = ""
        private var urlBase: String?
        private var found: [String: String] = [:]

        static func service(in xml: Data, location: URL) -> (type: String, control: URL)? {
            let delegate = DescriptionParser()
            let parser = XMLParser(data: xml)
            parser.delegate = delegate
            parser.parse()
            let base = delegate.urlBase.flatMap { URL(string: $0) } ?? location
            for type in wanServices {
                if let path = delegate.found[type], let url = URL(string: path, relativeTo: base) {
                    return (type, url.absoluteURL)
                }
            }
            return nil
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            text = ""
            if name == "service" { serviceType = ""; controlURL = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "serviceType": serviceType = value
            case "controlURL": controlURL = value
            case "URLBase": urlBase = value
            case "service": if !serviceType.isEmpty, !controlURL.isEmpty { found[serviceType] = controlURL }
            default: break
            }
            text = ""
        }
    }

    static func soapBody(service: String, action: String, arguments: [(String, String)]) -> String {
        func escaped(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let fields = arguments.map { "<\($0.0)>\(escaped($0.1))</\($0.0)>" }.joined()
        return "<?xml version=\"1.0\"?>"
            + "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            + "<s:Body><u:\(action) xmlns:u=\"\(service)\">\(fields)</u:\(action)></s:Body></s:Envelope>"
    }

    /// The text of the first `<name>` element in a SOAP answer.
    static func soapValue(_ name: String, in answer: String) -> String? {
        guard let open = answer.range(of: "<\(name)>"),
              let close = answer.range(of: "</\(name)>", range: open.upperBound..<answer.endIndex) else { return nil }
        return String(answer[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        return URLSession(configuration: configuration)
    }()

    /// One SOAP call; the answer's body when the router said 200.
    private static func soap(_ control: URL, service: String, action: String, arguments: [(String, String)]) async -> String? {
        var request = URLRequest(url: control)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data(soapBody(service: service, action: action, arguments: arguments).utf8)
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func upnpMap(gateway: String, port: UInt16) async -> Mapping? {
        // the gateway's own answer only: another device on the network that
        // calls itself a gateway is not the one in front of this Mac
        let found = await blocking {
            udpExchange(host: "239.255.255.250", port: 1900, payload: ssdpSearch, attempts: 2, collectFor: 1.5) { bytes, from in
                from == gateway && ssdpLocation(in: String(decoding: bytes, as: UTF8.self)) != nil
            }
        }
        var answer = found
        if answer == nil {
            // some routers ignore the multicast search on a Mac with several
            // interfaces but answer one sent straight to them
            answer = await blocking {
                udpExchange(host: gateway, port: 1900, payload: ssdpSearch, attempts: 1, collectFor: 1.5) { bytes, from in
                    from == gateway && ssdpLocation(in: String(decoding: bytes, as: UTF8.self)) != nil
                }
            }
        }
        guard let found = answer, let location = ssdpLocation(in: String(decoding: found, as: UTF8.self)),
              location.host == gateway,
              let (xml, _) = try? await session.data(from: location),
              let service = DescriptionParser.service(in: xml, location: location),
              service.control.host == gateway,
              let local = await blocking({ localAddress(toward: gateway) }),
              let addressAnswer = await soap(service.control, service: service.type, action: "GetExternalIPAddress", arguments: []),
              let external = soapValue("NewExternalIPAddress", in: addressAnswer), !external.isEmpty else { return nil }
        func add(lease: UInt32) async -> Bool {
            await soap(service.control, service: service.type, action: "AddPortMapping", arguments: [
                ("NewRemoteHost", ""), ("NewExternalPort", String(port)), ("NewProtocol", "TCP"),
                ("NewInternalPort", String(port)), ("NewInternalClient", local), ("NewEnabled", "1"),
                ("NewPortMappingDescription", "Vestitel"), ("NewLeaseDuration", String(lease)),
            ]) != nil
        }
        // some routers accept only permanent mappings (lease 0)
        var mapped = await add(lease: lifetime)
        if !mapped { mapped = await add(lease: 0) }
        guard mapped else { return nil }
        return Mapping(address: external, externalPort: port, internalPort: port,
                       method: .upnp(control: service.control, service: service.type))
    }
}
