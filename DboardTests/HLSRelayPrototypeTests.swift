import Foundation
import Network
import Testing
@testable import Dboard

@Suite(.serialized)
@MainActor
struct HLSRelayPrototypeTests {
    private let entry = URL(string: "https://ha.example.test/api/hls/fixture-secret/master_playlist.m3u8")!

    @Test func rejectsExternalOriginSchemePortAndTraversal() throws {
        let profile = try HLSRelayProfile(entry: entry)
        for reference in ["https://external.example.test/playlist.m3u8", "http://ha.example.test/playlist.m3u8",
                          "https://ha.example.test:444/playlist.m3u8", "//ha.example.test/playlist.m3u8",
                          "../playlist.m3u8", "%2e%2e/playlist.m3u8", "%252e%252e/playlist.m3u8",
                          "./segment%2f1.m4s", "./segment\\1.m4s", "playlist.m3u8?secret=x",
                          "playlist.m3u8#fragment", "https://user:password@ha.example.test/playlist.m3u8"] {
            #expect(throws: HLSRelayError.unsafeURL) { try profile.resolve(reference, relativeTo: entry) }
        }
    }

    @Test func rewritesMasterAndMediaWithoutLeakingHASecret() throws {
        let profile = try HLSRelayProfile(entry: entry)
        let master = Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000,CODECS=\"avc1.640028\"\nplaylist.m3u8\n".utf8)
        var registered: [URL] = []
        let rewritten = try profile.rewrite(master, source: entry) { url, _ in registered.append(url); return "/opaque/entry" }
        let output = try #require(String(data: rewritten, encoding: .utf8))
        #expect(!output.contains("fixture-secret") && !output.contains("ha.example.test"))
        #expect(output.contains("/opaque/entry") && registered.count == 1)
        let media = Data("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:2\n#EXT-X-MAP:URI=\"./init/abc.mp4\"\n#EXTINF:6.0,\n./segment/2.m4s\n".utf8)
        let local = try profile.rewrite(media, source: entry.deletingLastPathComponent().appendingPathComponent("playlist.m3u8")) { _, _ in "/opaque/resource" }
        #expect(String(decoding: local, as: UTF8.self).contains("URI=\"/opaque/resource\""))
        // Reloads are rechecked, including changes to an external URI.
        let poisoned = Data("#EXTM3U\n#EXTINF:6.0,\nhttps://external.example.test/segment/2.m4s\n".utf8)
        #expect(throws: HLSRelayError.unsafeURL) { try profile.rewrite(poisoned, source: entry) { _, _ in "/opaque/x" } }
    }

    @Test func rejectsUnknownReferencesAndUnsupportedHLSTags() throws {
        let profile = try HLSRelayProfile(entry: entry)
        for line in ["#EXT-X-PART:DURATION=1,URI=\"segment/2.1.m4s\"", "#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"segment/2.1.m4s\"",
                     "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"", "#EXT-X-BYTERANGE:128@0", "#EXT-X-CONTENT-STEERING:SERVER-URI=\"https://evil.test\""] {
            #expect(throws: HLSRelayError.unsupported) { try profile.rewrite(Data(("#EXTM3U\n" + line + "\n").utf8), source: entry) { _, _ in "/opaque/x" } }
        }
        #expect(throws: HLSRelayError.unsupported) { try profile.resolve("config.json", relativeTo: entry) }
    }

    @Test func rejectsOversizedResources() throws {
        let profile = try HLSRelayProfile(entry: entry)
        #expect(throws: HLSRelayError.tooLarge) {
            try profile.rewrite(Data(repeating: 65, count: HLSRelayProfile.playlistLimit + 1), source: entry) { _, _ in "/opaque/x" }
        }
        #expect(throws: HLSRelayError.tooLarge) { try HLSRelayFetcher.validateSize(Int64(HLSRelayProfile.mediaLimit + 1), kind: .segment) }
    }

    @Test func redirectsAreRefusedWithoutFollowingDestination() async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: entry) // Never resumed: no network request.
        defer { task.cancel() }
        let response = HTTPURLResponse(url: entry, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://external.example.test"])!
        let denied = await withCheckedContinuation { continuation in
            HLSRelayRedirectDenial().urlSession(session, task: task, willPerformHTTPRedirection: response,
                newRequest: URLRequest(url: URL(string: "https://external.example.test")!)) { request in
                    continuation.resume(returning: request == nil)
                }
        }
        #expect(denied)
        for status in [301, 302, 303, 307, 308, 401, 403] {
            #expect(throws: HLSRelayError.upstream) { try HLSRelayFetcher.validateStatus(status) }
        }
    }

    @Test func closedAndExpiredSessionsAreRejected() throws {
        let start = ContinuousClock().now
        var lease = HLSRelayLease(start: start)
        try lease.check(now: start)
        #expect(throws: HLSRelayError.expired) { try lease.check(now: start.advanced(by: .seconds(180))) }
        lease.close()
        #expect(throws: HLSRelayError.closed) { try lease.check(now: start) }
    }

    @Test func cancelledFetchDoesNotStartNetworkRequest() async {
        let fetcher = HLSRelayFetcher()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await fetcher.fetch(entry, kind: .playlist)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        await fetcher.close()
    }

    @Test func bindAndPeerPolicyAreStrictlyLoopback() {
        let parameters = ExperimentalHLSRelay.loopbackParameters()
        #expect(parameters.requiredLocalEndpoint == .hostPort(host: "127.0.0.1", port: .any))
        #expect(parameters.acceptLocalOnly && !parameters.includePeerToPeer)
        #expect(ExperimentalHLSRelay.permitsPeer(.hostPort(host: "127.0.0.1", port: 12345)))
        let hosts: [NWEndpoint.Host] = ["192.168.1.5", "10.0.0.5", "0.0.0.0", "::", "8.8.8.8"]
        for host in hosts {
            #expect(!ExperimentalHLSRelay.permitsPeer(.hostPort(host: host, port: 12345)))
        }
    }

    @Test func localHTTPAcceptsOnlyRegisteredOpaquePaths() throws {
        let secret = "fixture-local-secret"
        let id = UUID().uuidString.lowercased()
        let request = Data("GET /\(secret)/\(id) HTTP/1.1\r\nHost: 127.0.0.1:12345\r\n\r\n".utf8)
        #expect(try ExperimentalHLSRelay.resourceID(request, secret: secret, port: 12345) == id)
        for suffix in ["Range: bytes=0-10\r\n", "Host: external.example.test\r\n", "Authorization: Bearer fixture\r\n"] {
            let invalid = Data("GET /\(secret)/\(id) HTTP/1.1\r\nHost: 127.0.0.1:12345\r\n\(suffix)\r\n".utf8)
            #expect(throws: HLSRelayError.invalidRequest) { try ExperimentalHLSRelay.resourceID(invalid, secret: secret, port: 12345) }
        }
        let arbitrary = Data("GET https://ha.example.test/api/hls/secret/master_playlist.m3u8 HTTP/1.1\r\nHost: 127.0.0.1:12345\r\n\r\n".utf8)
        #expect(throws: HLSRelayError.invalidRequest) { try ExperimentalHLSRelay.resourceID(arbitrary, secret: secret, port: 12345) }
    }
}
