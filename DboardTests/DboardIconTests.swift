import Foundation
import Testing
import UIKit
@testable import Dboard

struct DboardIconTests {
    @Test func codableFormatIsStableAndNormalizesMaterialIdentifiers() throws {
        let icon = DboardIcon(identifier: " MDI:Heat_Pump ")
        #expect(icon == .material("heat-pump"))
        #expect(DboardIcon(materialIdentifier: "lightbulb") == .material("mdi:lightbulb"))
        let data = try JSONEncoder().encode(icon)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["source": "material", "name": "heat-pump"])
        #expect(try JSONDecoder().decode(DboardIcon.self, from: data) == icon)
    }

    @Test func futureSavedConfigurationCanRoundTripMixedIcons() throws {
        let icons: [DboardIcon] = [.system("house.fill"), .material("mdi:garage"), .fallback]
        let data = try JSONEncoder().encode(icons)
        #expect(try JSONDecoder().decode([DboardIcon].self, from: data) == [
            .system("house.fill"), .material("garage"), .fallback
        ])
    }

    @Test func customAndCardIconsHavePriority() {
        let resolver = HAIconResolver()
        let entity = makeEntity("light.desk", attributes: ["icon": .string("mdi:garage")])
        #expect(resolver.resolve(entity: entity, customIcon: .system("star.fill"), cardIcon: .system("bolt.fill")) == .system("star.fill"))
        #expect(resolver.resolve(entity: entity, customIcon: .system(""), cardIcon: .system("bolt.fill")) == .system("bolt.fill"))
    }

    @Test func resolvesKnownDomainsAndDeviceClasses() {
        let resolver = HAIconResolver()
        #expect(resolver.resolve(entity: makeEntity("light.desk")) == DboardIconLibrary.lights)
        #expect(resolver.resolve(entity: makeEntity("binary_sensor.entry", attributes: ["device_class": .string("door")])) == DboardIconLibrary.doors)
        #expect(resolver.resolve(entity: makeEntity("sensor.room", attributes: ["device_class": .string("humidity")])) == DboardIconLibrary.humidity)
    }

    @Test func resolvesOnlyKnownMaterialAssets() {
        let resolver = HAIconResolver()
        let known = makeEntity("cover.garage", attributes: ["icon": .string("mdi:garage")])
        #expect(resolver.resolve(entity: known) == .material("garage"))
        let unknown = makeEntity("cover.other", attributes: ["icon": .string("mdi:not-embedded")])
        #expect(resolver.resolve(entity: unknown) == .fallback)
        let malformed = makeEntity("cover.other", attributes: ["icon": .string("http://example.test/icon.svg")])
        #expect(resolver.resolve(entity: malformed) == .fallback)
    }

    @Test func unknownDomainsAndUnavailableEntitiesAlwaysHaveFallbacks() {
        let resolver = HAIconResolver()
        #expect(resolver.resolve(entity: makeEntity("mystery.one")) == .fallback)
        #expect(resolver.resolve(entity: makeEntity("light.offline", state: "unavailable")) == DboardIconLibrary.unavailable)
    }

    @Test @MainActor func allMaterialAssetsAreCompiledLocally() {
        #expect(MaterialIconCatalog.assetNames.count == 4)
        for assetName in MaterialIconCatalog.assetNames.values {
            #expect(UIImage(named: assetName) != nil)
        }
    }

    private func makeEntity(
        _ id: String, state: String = "off", attributes: [String: JSONValue] = [:]
    ) -> HAEntity {
        HAEntity(entityID: id, state: state, attributes: attributes)
    }
}
