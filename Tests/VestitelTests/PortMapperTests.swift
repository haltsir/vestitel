import Foundation
import Testing
@testable import Vestitel

/// The router conversations of PortMapper, byte for byte and tag for tag;
/// the conversations themselves need a router.
struct PortMapperTests {
    @Test func privateAddressesAreNotAnnounced() {
        for address in ["10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.1.1", "100.64.0.1", "100.127.255.254",
                        "127.0.0.1", "169.254.1.1", "0.0.0.0", "", "not an address", "1.2.3"] {
            #expect(PortMapper.isPrivate(address), "\(address)")
        }
        for address in ["203.0.113.5", "8.8.8.8", "172.15.0.1", "172.32.0.1", "100.63.255.255", "100.128.0.1", "192.167.1.1"] {
            #expect(!PortMapper.isPrivate(address), "\(address)")
        }
    }

    @Test func gatewayFromRouteOutput() {
        let output = """
               route to: default
            destination: default
                   mask: default
                gateway: 192.168.1.1
              interface: en1
            """
        #expect(PortMapper.gateway(inRouteOutput: output) == "192.168.1.1")
        #expect(PortMapper.gateway(inRouteOutput: "    gateway: utun4\n") == nil)
        #expect(PortMapper.gateway(inRouteOutput: "route: writing to routing socket: not in table") == nil)
    }

    @Test func natPMPMessages() {
        #expect(PortMapper.natPMPAddressRequest == [0, 0])
        #expect(PortMapper.natPMPAddress(in: [0, 128, 0, 0, 0, 0, 1, 44, 203, 0, 113, 5]) == "203.0.113.5")
        // result code 3 (network failure), a truncated answer, the wrong opcode
        #expect(PortMapper.natPMPAddress(in: [0, 128, 0, 3, 0, 0, 1, 44, 0, 0, 0, 0]) == nil)
        #expect(PortMapper.natPMPAddress(in: [0, 128, 0, 0]) == nil)
        #expect(PortMapper.natPMPAddress(in: [0, 130, 0, 0, 0, 0, 1, 44, 203, 0, 113, 5]) == nil)

        // 47821 = 0xBACD, 7200 = 0x1C20
        #expect(PortMapper.natPMPMapRequest(internalPort: 47821, externalPort: 47821, lifetime: 7200)
                == [0, 2, 0, 0, 0xBA, 0xCD, 0xBA, 0xCD, 0, 0, 0x1C, 0x20])
        let granted: [UInt8] = [0, 130, 0, 0, 0, 0, 1, 44, 0xBA, 0xCD, 0xC3, 0x50, 0, 0, 0x1C, 0x20]
        #expect(PortMapper.natPMPMappedPort(in: granted, internalPort: 47821) == 50000)
        #expect(PortMapper.natPMPMappedPort(in: granted, internalPort: 47822) == nil)
        var refused = granted
        refused[3] = 2   // not authorised
        #expect(PortMapper.natPMPMappedPort(in: refused, internalPort: 47821) == nil)
    }

    @Test func ssdp() {
        let search = String(decoding: PortMapper.ssdpSearch, as: UTF8.self)
        #expect(search.hasPrefix("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\n"))
        #expect(search.hasSuffix("InternetGatewayDevice:1\r\n\r\n"))
        let answer = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=120\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLocation: http://192.168.1.1:5000/rootDesc.xml\r\n\r\n"
        #expect(PortMapper.ssdpLocation(in: answer)?.absoluteString == "http://192.168.1.1:5000/rootDesc.xml")
        #expect(PortMapper.ssdpLocation(in: "HTTP/1.1 200 OK\r\n\r\n") == nil)
    }

    @Test func deviceDescription() throws {
        let xml = """
            <?xml version="1.0"?>
            <root xmlns="urn:schemas-upnp-org:device-1-0">
              <device>
                <deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>
                <serviceList><service>
                  <serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType>
                  <controlURL>/ctl/L3F</controlURL>
                </service></serviceList>
                <deviceList><device><deviceList><device>
                  <serviceList><service>
                    <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
                    <controlURL>/ctl/IPConn</controlURL>
                    <eventSubURL>/evt/IPConn</eventSubURL>
                  </service></serviceList>
                </device></deviceList></device></deviceList>
              </device>
            </root>
            """
        let location = try #require(URL(string: "http://192.168.1.1:5000/rootDesc.xml"))
        let service = try #require(PortMapper.DescriptionParser.service(in: Data(xml.utf8), location: location))
        #expect(service.type == "urn:schemas-upnp-org:service:WANIPConnection:1")
        #expect(service.control.absoluteString == "http://192.168.1.1:5000/ctl/IPConn")
        #expect(PortMapper.DescriptionParser.service(in: Data("<root><device/></root>".utf8), location: location) == nil)
    }

    @Test func soap() {
        let body = PortMapper.soapBody(service: "urn:schemas-upnp-org:service:WANIPConnection:1", action: "AddPortMapping",
                                       arguments: [("NewExternalPort", "47821"), ("NewPortMappingDescription", "A & B")])
        #expect(body.contains(#"<u:AddPortMapping xmlns:u="urn:schemas-upnp-org:service:WANIPConnection:1">"#))
        #expect(body.contains("<NewExternalPort>47821</NewExternalPort><NewPortMappingDescription>A &amp; B</NewPortMappingDescription>"))
        let answer = "<s:Envelope><s:Body><u:GetExternalIPAddressResponse><NewExternalIPAddress>203.0.113.5</NewExternalIPAddress></u:GetExternalIPAddressResponse></s:Body></s:Envelope>"
        #expect(PortMapper.soapValue("NewExternalIPAddress", in: answer) == "203.0.113.5")
        #expect(PortMapper.soapValue("NewExternalIPAddress", in: "<s:Fault/>") == nil)
    }
}
