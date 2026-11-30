import Foundation

/// Deliberately contains no URLs, credentials, NSError payloads or arbitrary server text.
nonisolated enum HLSPlaybackErrorCategory: String, Sendable {
    case negotiation = "Négociation", relay = "Relais", playlist = "Playlist incompatible"
    case avPlayer = "AVPlayer", network = "Réseau"
}

nonisolated enum HLSPlaybackStep: String, Sendable {
    case stopped = "Image de secours", negotiating = "Négociation HA", relay = "Ouverture du relais"
    case player = "Préparation AVPlayer", firstFrame = "Attente image et progression"
    case playing = "Lecture confirmée", buffering = "Mise en mémoire tampon", failed = "Tentative échouée"
}

extension HLSRelayError {
    nonisolated var playbackCategory: HLSPlaybackErrorCategory {
        switch self {
        case .unsupported: .playlist
        case .upstream, .network: .network
        default: .relay
        }
    }
}

/// Frame availability alone is insufficient; a running media clock must advance too.
nonisolated struct HLSPlaybackEvidence {
    private(set) var frameReady = false
    private(set) var running = false
    private(set) var advanced = false
    private(set) var seconds: Double?
    private var previous: Double?
    var confirmed: Bool { frameReady && running && advanced }
    mutating func frame() { frameReady = true }
    mutating func setRunning(_ value: Bool) {
        running = value
        if !value { advanced = false; previous = nil }
    }
    mutating func sample(_ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        seconds = value
        if running, let previous { advanced = value > previous + 0.01 }
        else { advanced = false }
        previous = value
    }
}
