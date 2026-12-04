import Foundation

/// Read-only projection of the one requested entity; no subscriptions or synthetic media data.
nonisolated struct HAAppleTVSnapshot {
    static let entityID = "media_player.apple_tv_4k"
    let entity: HAEntity?
    var selectedEntityID: String = Self.entityID
    var playerName: String {
        attribute("friendly_name") ?? (selectedEntityID == Self.entityID ? "Apple TV 4K" : selectedEntityID)
    }
    var fallbackSymbol: String { selectedEntityID == Self.entityID ? "apple.logo" : "play.rectangle.fill" }
    var isAvailable: Bool { entity?.entityID == selectedEntityID && entity?.availability == .available }
    var canOpenMediaSheet: Bool { isAvailable && (entity?.state == "playing" || entity?.state == "paused") }
    var isPlaying: Bool { isAvailable && entity?.state == "playing" }
    var isOff: Bool { ["off", "standby"].contains(entity?.state ?? "") }
    private func attribute(_ key: String) -> String? {
        guard let value = entity?.attributes[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    var picture: String? { isPlaying ? attribute("entity_picture") : nil }
    var title: String { isPlaying ? attribute("media_title") ?? playerName : playerName }
    var subtitle: String {
        guard isAvailable else { return entity.map { _ in "Indisponible" } ?? "Source introuvable" }
        if isPlaying { return attribute("media_artist") ?? attribute("app_name") ?? "En lecture" }
        switch entity?.state {
        case "off", "standby": return "En veille"
        case "paused": return "En pause"
        case "buffering": return "Chargement…"
        case "idle", "on": return "À l’arrêt"
        default: return "État inconnu"
        }
    }
    var powerCommand: HACommand? {
        guard isAvailable, let entity, ["off", "standby", "on", "idle", "playing", "paused", "buffering"].contains(entity.state) else { return nil }
        let feature = isOff ? 128 : 256 // MediaPlayerEntityFeature TURN_ON / TURN_OFF.
        guard (entity.attributes["supported_features"]?.intValue ?? 0) & feature != 0 else { return nil }
        return .mediaPlayerPower(entityID: selectedEntityID, on: isOff)
    }
}


nonisolated enum HAMediaTransportAction: Equatable, Sendable {
    case play, pause, previous, next, seek(Double)

    var service: String {
        switch self {
        case .play: "media_play"
        case .pause: "media_pause"
        case .previous: "media_previous_track"
        case .next: "media_next_track"
        case .seek: "media_seek"
        }
    }
    var feature: Int {
        switch self { case .play: 16384; case .pause: 1; case .previous: 16; case .next: 32; case .seek: 2 }
    }
}

extension HAAppleTVSnapshot {
    var hasMedia: Bool { isAvailable && ["playing", "paused", "buffering"].contains(entity?.state ?? "") }
    var sheetTitle: String { hasMedia ? attribute("media_title") ?? playerName : playerName }
    var sheetSubtitle: String { hasMedia ? attribute("media_artist") ?? attribute("app_name") ?? subtitle : subtitle }
    var sheetPicture: String? { hasMedia ? attribute("entity_picture") : nil }
    var duration: Double? {
        guard hasMedia, case let .number(value) = entity?.attributes["media_duration"], value.isFinite, value > 0 else { return nil }
        return value
    }
    var position: Double? {
        guard let duration, case let .number(value) = entity?.attributes["media_position"], value.isFinite, value >= 0 else { return nil }
        return min(duration, value)
    }
    func supports(_ action: HAMediaTransportAction) -> Bool {
        guard isAvailable, !isOff, let entity, ["on", "idle", "playing", "paused", "buffering"].contains(entity.state),
              (entity.attributes["supported_features"]?.intValue ?? 0) & action.feature != 0 else { return false }
        switch action {
        case .play: return entity.state != "playing" && entity.state != "buffering"
        case .pause: return entity.state == "playing" || entity.state == "buffering"
        case let .seek(value): return position != nil && value.isFinite && value >= 0 && value <= (duration ?? 0)
        case .previous, .next: return true
        }
    }
}

// Artwork sources are read-only: commands always remain on the control snapshot.
extension HAAppleTVSnapshot {
    func artworkPicture(from source: HAAppleTVSnapshot) -> String? {
        guard hasMedia, source.hasMedia else { return nil }
        if selectedEntityID != source.selectedEntityID {
            // A separate player can retain artwork for an unrelated session.
            guard let title = attribute("media_title"),
                  let sourceTitle = source.attribute("media_title"),
                  title.compare(sourceTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else { return nil }
        }
        return source.sheetPicture
    }

    func artworkIdentity(from source: HAAppleTVSnapshot) -> String? {
        guard let picture = artworkPicture(from: source) else { return nil }
        return [selectedEntityID, source.selectedEntityID, sheetTitle, source.sheetTitle,
                attribute("media_content_id") ?? "", source.attribute("media_content_id") ?? "", picture]
            .joined(separator: "\u{001F}")
    }
}
