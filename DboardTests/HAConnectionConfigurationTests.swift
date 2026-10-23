import Foundation
import Testing
@testable import Dboard

struct HAConnectionConfigurationTests {
    @Test func normalizesSecureURL() throws {
        let value = try HAConnectionConfiguration(serverAddress: " https://ha.example.com:8123/base/ ")
        #expect(value.serverURL.absoluteString == "https://ha.example.com:8123/base")
        #expect(value.webSocketURL.absoluteString == "wss://ha.example.com:8123/api/websocket")
    }

    @Test func acceptsLocalHTTP() throws {
        let value = try HAConnectionConfiguration(serverAddress: "http://homeassistant.local:8123")
        #expect(value.webSocketURL.absoluteString == "ws://homeassistant.local:8123/api/websocket")
    }

    @Test func validatesDualEndpointRules() throws {
        #expect(throws: HAConnectionConfiguration.ValidationError.missingEndpoint) {
            try HAConnectionConfiguration(localAddress: nil, remoteAddress: nil)
        }
        #expect(throws: HAConnectionConfiguration.ValidationError.insecureRemoteURL) {
            try HAConnectionConfiguration(localAddress: nil, remoteAddress: "http://192.168.1.10:8123")
        }
    }

    @Test(arguments: ["", "ftp://ha.example.com", "https://", "http://ha.example.com", "https://ha.example.com:70000", "https://user:password@ha.example.com", "https://ha.example.com?token=secret"])
    func rejectsInvalidOrUnsafeURL(_ address: String) {
        #expect(throws: Error.self) { try HAConnectionConfiguration(serverAddress: address) }
    }
}
