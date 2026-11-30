import Foundation

nonisolated enum HLSRelayError: Error, Equatable, Sendable {
    case unsafeURL, unsupported, invalidRequest, tooLarge, capacity, closed, expired, upstream, network
}

nonisolated enum HLSRelayResourceKind: Equatable, Sendable { case playlist, segment, initialization }

/// Intentionally NOT a general HLS parser. All diagnostics are fixed errors without URLs.
nonisolated struct HLSRelayProfile: Sendable {
    private let entry: URL
    private let directory: URL
    static let playlistLimit = 256 * 1024
    static let mediaLimit = 8 * 1024 * 1024
    static let resourceLimit = 256

    init(entry: URL) throws {
        guard let c = URLComponents(url: entry, resolvingAgainstBaseURL: false),
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              let host = c.host, c.scheme == "https" || (c.scheme == "http" && HAConnectionConfiguration.isLocal(host: host)),
              !c.percentEncodedPath.contains("%"),
              ["master_playlist.m3u8", "playlist.m3u8"].contains(entry.lastPathComponent),
              !c.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw HLSRelayError.unsafeURL }
        self.entry = entry
        directory = entry.deletingLastPathComponent()
    }

    func resolve(_ raw: String, relativeTo parent: URL) throws -> (URL, HLSRelayResourceKind) {
        // No escaped components, query/fragment, userinfo, protocol-relative URLs, or traversal.
        guard !raw.isEmpty, !raw.contains("%"), !raw.contains("\\"), !raw.hasPrefix("//"),
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              !raw.split(separator: "/").contains(where: { $0 == ".." }),
              let url = URL(string: raw, relativeTo: parent)?.absoluteURL,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.scheme == entry.scheme, c.host?.lowercased() == entry.host?.lowercased(),
              (c.port ?? (c.scheme == "https" ? 443 : 80)) == (entry.port ?? (entry.scheme == "https" ? 443 : 80)),
              c.path.hasPrefix(directory.path.hasSuffix("/") ? directory.path : directory.path + "/") else { throw HLSRelayError.unsafeURL }
        let relative = String(c.path.dropFirst(directory.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if ["master_playlist.m3u8", "playlist.m3u8"].contains(relative) { return (url, .playlist) }
        if relative.range(of: #"\Asegment/[0-9]+\.(m4s|ts)\z"#, options: .regularExpression) != nil { return (url, .segment) }
        if relative.range(of: #"\Ainit/[A-Za-z0-9_-]+\.mp4\z"#, options: .regularExpression) != nil { return (url, .initialization) }
        throw HLSRelayError.unsupported
    }

    func rewrite(_ data: Data, source: URL, register: (URL, HLSRelayResourceKind) throws -> String) throws -> Data {
        guard data.count <= Self.playlistLimit else { throw HLSRelayError.tooLarge }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw HLSRelayError.unsupported }
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard lines.first == "#EXTM3U", lines.count <= 2048 else { throw HLSRelayError.unsupported }
        var output = ["#EXTM3U"]
        var pending: HLSRelayResourceKind?
        var master = false
        var media = false
        for line in lines.dropFirst() {
            guard line.utf8.count <= 4096 else { throw HLSRelayError.tooLarge }
            if !line.hasPrefix("#") {
                guard let expected = pending else { throw HLSRelayError.unsupported }
                let (url, kind) = try resolve(line, relativeTo: source)
                guard kind == expected else { throw HLSRelayError.unsupported }
                output.append(try register(url, kind)); pending = nil
                continue
            }
            guard line.hasPrefix("#EXT") else { continue } // Never forward arbitrary comments.
            guard pending == nil else { throw HLSRelayError.unsupported }
            let pieces = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let tag = String(pieces[0]); let value = pieces.count == 2 ? String(pieces[1]) : ""
            switch tag {
            case "#EXT-X-STREAM-INF":
                guard !media, matches(value, #"\ABANDWIDTH=[0-9]+,CODECS=\"[A-Za-z0-9., -]+\"\z"#) else { throw HLSRelayError.unsupported }
                master = true; pending = .playlist; output.append(line)
            case "#EXTINF":
                guard !master, matches(value, #"\A[0-9]+(\.[0-9]+)?,\z"#) else { throw HLSRelayError.unsupported }
                media = true; pending = .segment; output.append(line)
            case "#EXT-X-MAP":
                guard !master, value.hasPrefix("URI=\""), value.hasSuffix("\"") else { throw HLSRelayError.unsupported }
                let raw = String(value.dropFirst(5).dropLast())
                guard !raw.contains("\"") else { throw HLSRelayError.unsupported }
                let (url, kind) = try resolve(raw, relativeTo: source)
                guard kind == .initialization else { throw HLSRelayError.unsupported }
                media = true; output.append("#EXT-X-MAP:URI=\"\(try register(url, kind))\"")
            case "#EXT-X-VERSION", "#EXT-X-TARGETDURATION", "#EXT-X-MEDIA-SEQUENCE", "#EXT-X-DISCONTINUITY-SEQUENCE":
                guard matches(value, #"\A[0-9]{1,12}\z"#) else { throw HLSRelayError.unsupported }
                output.append(line)
            case "#EXT-X-PROGRAM-DATE-TIME":
                guard HAISO8601.date(.string(value)) != nil,
                      matches(value, #"\A[0-9TZ:+.\-]+\z"#) else { throw HLSRelayError.unsupported }
                output.append(line)
            case "#EXT-X-START":
                guard matches(value, #"\ATIME-OFFSET=-?[0-9]+(\.[0-9]+)?(,PRECISE=(YES|NO))?\z"#) else { throw HLSRelayError.unsupported }
                output.append(line)
            case "#EXT-X-DISCONTINUITY", "#EXT-X-ENDLIST", "#EXT-X-INDEPENDENT-SEGMENTS":
                guard pieces.count == 1 else { throw HLSRelayError.unsupported }; output.append(line)
            default:
                // Includes LL-HLS, KEY/SESSION-KEY, MEDIA, BYTERANGE, steering and unknown extensions.
                throw HLSRelayError.unsupported
            }
        }
        guard pending == nil, master != media else { throw HLSRelayError.unsupported }
        let rewritten = Data((output.joined(separator: "\n") + "\n").utf8)
        guard rewritten.count <= Self.playlistLimit else { throw HLSRelayError.tooLarge }
        return rewritten
    }

    private func matches(_ value: String, _ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
}

/// Monotonic deadline remains effective even if the expiry task is delayed.
nonisolated struct HLSRelayLease {
    private let deadline: ContinuousClock.Instant
    private var closed = false
    init(start: ContinuousClock.Instant = ContinuousClock().now) { deadline = start.advanced(by: .seconds(180)) }
    mutating func close() { closed = true }
    func check(now: ContinuousClock.Instant = ContinuousClock().now) throws {
        guard !closed else { throw HLSRelayError.closed }
        guard now < deadline else { throw HLSRelayError.expired }
    }
}
