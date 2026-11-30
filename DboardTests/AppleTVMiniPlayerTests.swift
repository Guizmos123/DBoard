import Foundation
import Testing
@testable import Dboard

@MainActor
struct AppleTVMiniPlayerTests {
    @Test func mediaMetadataTracksRealPlaybackState() {
        var entity = HAEntity(entityID: HAAppleTVSnapshot.entityID, state: "playing", attributes: [
            "media_title": .string("Titre du média"), "media_artist": .string("Artiste"),
            "app_name": .string("Application"), "entity_picture": .string("/api/media_player_proxy/apple_tv_4k")
        ])
        var media = HAAppleTVSnapshot(entity: entity)
        #expect(media.title == "Titre du média")
        #expect(media.subtitle == "Artiste")
        #expect(media.picture != nil)
        entity.attributes.removeValue(forKey: "media_artist")
        #expect(HAAppleTVSnapshot(entity: entity).subtitle == "Application")
        for (state, label) in [("paused", "En pause"), ("off", "En veille"), ("standby", "En veille"), ("idle", "À l’arrêt")] {
            entity.state = state; media = .init(entity: entity)
            #expect(media.title == "Apple TV 4K")
            #expect(media.subtitle == label)
            #expect(media.picture == nil)
        }
    }

    @Test func powerAvailabilityUsesActualEntityAndFeatureBits() {
        for (state, features, enabled) in [("off", 128, true), ("off", 256, false), ("playing", 256, true), ("playing", 128, false), ("unavailable", 384, false), ("unknown", 384, false)] {
            let entity = HAEntity(entityID: HAAppleTVSnapshot.entityID, state: state, attributes: ["supported_features": .number(Double(features))])
            #expect((HAAppleTVSnapshot(entity: entity).powerCommand != nil) == enabled)
        }
        #expect(HAAppleTVSnapshot(entity: nil).powerCommand == nil)
        #expect(HAAppleTVSnapshot(entity: nil).subtitle == "Source introuvable")
    }

    @Test func sheetKeepsPausedMetadataAndValidatesProgressAndTransport() {
        var entity = HAEntity(entityID: HAAppleTVSnapshot.entityID, state: "paused", attributes: [
            "media_title": .string("Film"), "media_artist": .string("Artiste"), "entity_picture": .string("/api/image"),
            "media_duration": .number(120), "media_position": .number(30), "supported_features": .number(16384 + 1 + 2 + 16 + 32)
        ])
        var media = HAAppleTVSnapshot(entity: entity)
        #expect(media.title == "Apple TV 4K") // Mini-player presentation remains unchanged.
        #expect(media.sheetTitle == "Film")
        #expect(media.sheetSubtitle == "Artiste")
        #expect(media.sheetPicture == "/api/image")
        #expect(media.duration == 120 && media.position == 30)
        #expect(media.supports(.play) && !media.supports(.pause))
        #expect(media.supports(.previous) && media.supports(.next))
        #expect(media.supports(.seek(0)) && media.supports(.seek(120)))
        #expect(!media.supports(.seek(-1)) && !media.supports(.seek(121)) && !media.supports(.seek(.nan)))
        entity.state = "playing"; media = .init(entity: entity)
        #expect(media.supports(.pause) && !media.supports(.play))
        entity.attributes.removeValue(forKey: "supported_features"); media = .init(entity: entity)
        #expect(!media.supports(.seek(30)) && !media.supports(.next))
        #expect(media.position == 30) // Read-only progression remains available without seek.
        entity.attributes["media_duration"] = .number(.infinity)
        #expect(HAAppleTVSnapshot(entity: entity).duration == nil)
        entity.state = "off"
        #expect(!HAAppleTVSnapshot(entity: entity).hasMedia)
        #expect(HAAppleTVSnapshot(entity: entity).sheetPicture == nil)
    }

    @Test func artworkCannotSendAuthorizationToAnotherOrigin() throws {
        let base = try #require(URL(string: "https://ha.example.test/ha"))
        let relative = try #require(HACameraImageClient.entityPictureURL("/api/media_player_proxy/apple_tv_4k?token=test", serverURL: base))
        #expect(relative.path == "/ha/api/media_player_proxy/apple_tv_4k")
        #expect(relative.query == "token=test")
        #expect(HACameraImageClient.entityPictureURL("https://ha.example.test/api/image", serverURL: base) != nil)
        for path in ["https://evil.test/image", "//evil.test/image", "http://ha.example.test/image", "https://ha.example.test:444/image", "https://user:password@ha.example.test/image", "data:image/png;base64,test"] {
            #expect(HACameraImageClient.entityPictureURL(path, serverURL: base) == nil)
        }
    }
}
