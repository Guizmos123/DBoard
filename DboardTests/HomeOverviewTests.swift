import Foundation
import SwiftUI
import Testing
@testable import Dboard

@MainActor
struct HomeOverviewTests {
    @Test func slideshowAutoplayDefaultsOnAndPersistsIndependentlyOfContextualAnimations() throws {
        let suite = "HomeOverviewTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"contextualAnimations":false,"showsSlideVehicle":false}"#.utf8),
                     forKey: HomeOverviewPreferencesStore.storageKey)

        let store = HomeOverviewPreferencesStore(defaults: defaults)
        #expect(store.preferences.automaticallyAdvancesSlides)
        #expect(!store.preferences.contextualAnimations)

        var preferences = store.preferences
        preferences.automaticallyAdvancesSlides = false
        preferences.contextualAnimations = true
        store.preferences = preferences

        let reloaded = HomeOverviewPreferencesStore(defaults: defaults)
        #expect(!reloaded.preferences.automaticallyAdvancesSlides)
        #expect(reloaded.preferences.contextualAnimations)
        #expect(!reloaded.preferences.showsSlideVehicle)
        #expect(reloaded.preferences.orderedSlides == store.preferences.orderedSlides)
        reloaded.resetDisplayPreferences()
        #expect(reloaded.preferences.automaticallyAdvancesSlides)
    }

    @Test func outletAssociationsAreBackwardCompatibleDeduplicatedAndPersistent() throws {
        let legacy = try JSONDecoder().decode(HomeOverviewPreferences.self, from: Data("{\"lightsGroupID\":\"group.legacy\"}".utf8))
        #expect(legacy.selectedOutletIDs.isEmpty)
        #expect(legacy.lightsGroupID == "group.legacy")
        var preferences = legacy
        preferences.selectedOutletIDs = ["switch.coffee", "switch.coffee", "switch.desk", "light.wrong", "switch."]
        #expect(preferences.configuredOutletIDs == ["switch.coffee", "switch.desk"])
        let restored = try JSONDecoder().decode(HomeOverviewPreferences.self, from: JSONEncoder().encode(preferences))
        #expect(restored.configuredOutletIDs == preferences.configuredOutletIDs)
        #expect(restored.lightsGroupID == "group.legacy")
    }

    @Test func displayResetPreservesEverySourceAndOutletAssociation() throws {
        let suite = "SourcesResetTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HomeOverviewPreferencesStore(defaults: defaults)
        var preferences = store.preferences
        preferences.selectedOutletIDs = ["switch.coffee", "switch.absent"]
        preferences.lightsGroupID = "group.custom"
        preferences.includedLightIDs = ["light.custom"]
        preferences.mediaPlayerEntityID = "media_player.control"
        preferences.artworkMediaPlayerEntityID = "media_player.artwork"
        preferences.cameraAssociations = [.init(name: "Custom", motionEntityID: "binary_sensor.custom", cameraEntityID: "camera.custom", priority: 2)]
        preferences.defaultCameraID = "camera.custom"
        preferences.automaticallyFocusesDetectedCamera = false
        preferences.detectionHighlightSeconds = 60
        store.preferences = preferences
        store.preferences.showsEnergy = true
        store.preferences.showsSlideMedia = true
        store.resetDisplayPreferences()
        let reloaded = HomeOverviewPreferencesStore(defaults: defaults).preferences
        #expect(reloaded == preferences)
        #expect(reloaded.configuredOutletIDs == ["switch.coffee", "switch.absent"])
    }

    @Test func lightGroupCountsMembersWithoutInventingUnavailableValues() {
        let store = HomeOverviewStore()
        let entities = dictionary([
            entity("group.lumiere_2", "on", attributes: ["entity_id": .array([.string("light.salon"), .string("light.cuisine"), .string("light.absente")])]),
            entity("light.salon", "on"), entity("light.cuisine", "off")
        ])
        let summary = store.countSummary(title: "Lumières", groupID: "group.lumiere_2", entities: entities)
        #expect(summary.activeCount == 1)
        #expect(summary.inactiveCount == 1)
        #expect(summary.unknownCount == 1)
        #expect(summary.level == .attention)
    }

    @Test func unavailableGroupKeepsGlobalStateWithoutFakeCounter() {
        let store = HomeOverviewStore()
        let summary = store.countSummary(title: "Lumières", groupID: "group.lumiere_2", entities: dictionary([entity("group.lumiere_2", "unavailable")]))
        #expect(summary.activeCount == nil)
        #expect(summary.unknownCount == 1)
        #expect(summary.level == .unknown)
    }

    @Test func openingsNeverTreatUnknownAsClosed() {
        let store = HomeOverviewStore()
        var preferences = HomeOverviewPreferences.defaults
        preferences.showsAdditionalOpenings = false
        let entities = dictionary([
            entity(preferences.doorsGroupID, "on", attributes: ["entity_id": .array([.string("binary_sensor.front")])]),
            entity(preferences.windowsGroupID, "off", attributes: ["entity_id": .array([.string("binary_sensor.window")])]),
            entity("binary_sensor.front", "on"), entity("binary_sensor.window", "unknown")
        ])
        let summary = store.openings(preferences: preferences, entities: entities)
        #expect(summary.activeCount == 1)
        #expect(summary.inactiveCount == 0)
        #expect(summary.unknownCount == 1)
    }

    @Test(arguments: [
        ("disarmed", HomeOverviewLevel.normal), ("armed_home", .active), ("armed_night", .active),
        ("armed_away", .active), ("arming", .attention), ("pending", .attention),
        ("triggered", .critical), ("unavailable", .unknown), ("unknown", .unknown)
    ])
    func alarmStatesAreDeterministic(state: String, level: HomeOverviewLevel) {
        let summary = HomeOverviewStore().alarm(entityID: "alarm_control_panel.alarmo", entities: dictionary([entity("alarm_control_panel.alarmo", state)]))
        #expect(summary.level == level)
    }

    @Test(arguments: [
        ("armed_home", HomeAlarmPresentation.home, "Alarme activée · Présence", false),
        ("armed_away", .away, "Alarme activée · Absence", false),
        ("armed_night", .night, "Alarme activée · Nuit", false),
        ("armed_vacation", .vacation, "Alarme activée · Vacances", false),
        ("armed_custom_bypass", .customBypass, "Alarme activée · Personnalisée", false),
        ("arming", .arming, "Armement en cours", true),
        ("pending", .pending, "Alarme · Temporisation", true),
        ("triggered", .triggered, "Alarme déclenchée", true)
    ])
    func alarmDecorationReflectsConfirmedMode(state: String, expected: HomeAlarmPresentation, label: String, pulses: Bool) {
        let presentation = HomeAlarmPresentation(state: state, isConfirmed: true, isVisible: true)
        #expect(presentation == expected)
        #expect(presentation?.label == label)
        #expect(presentation?.pulses == pulses)
        #expect(HomeAlarmPresentation(state: state, isConfirmed: false, isVisible: true) == nil)
        #expect(HomeAlarmPresentation(state: state, isConfirmed: true, isVisible: false) == nil)
    }

    @Test(arguments: ["disarmed", "missing", "unknown", "unavailable", "unexpected_state"])
    func inactiveOrUnknownAlarmNeverShowsAnArmedDecoration(state: String) {
        #expect(HomeAlarmPresentation(state: state, isConfirmed: true, isVisible: true) == nil)
    }

    @Test func alarmBadgeStaysInsideExistingDashboardMargins() {
        #expect(-HomeAlarmBadgeLayout.topOffset <= HomeAlarmBadgeLayout.outerPadding)
        #expect(HomeAlarmBadgeLayout.topOffset + HomeAlarmBadgeLayout.height <= HomeAlarmBadgeLayout.surfacePadding)
    }

    @Test func alarmOverlayDoesNotChangeDashboardMeasuredSize() {
        for scheme in [ColorScheme.light, .dark] {
            for width in [CGFloat(320), 390, 430] {
                func measure(_ presentation: HomeAlarmPresentation?) -> CGSize {
                    let view = HomeDashboardSurface(alarmPresentation: presentation) {
                        VStack(spacing: 18) {
                            Color.clear.frame(height: 240)
                            Color.clear.frame(height: 180)
                            Color.clear.frame(height: 70)
                        }
                    }
                    .environment(\.colorScheme, scheme)
                    let host = UIHostingController(rootView: view)
                    return host.sizeThatFits(in: CGSize(width: width, height: 900))
                }

                let baseline = measure(nil)
                #expect(baseline.height > 0)
                for presentation in HomeAlarmPresentation.allCases {
                    let size = measure(presentation)
                    #expect(abs(size.width - baseline.width) < 0.5)
                    #expect(abs(size.height - baseline.height) < 0.5)
                }
            }
        }
    }

    @Test func simultaneousCameraTransitionsUseStablePriority() {
        let store = HomeOverviewStore()
        var preferences = HomeOverviewPreferences.defaults
        preferences.cameraAssociations = [
            .init(name: "B", motionEntityID: "binary_sensor.b", cameraEntityID: "camera.b", priority: 2),
            .init(name: "A", motionEntityID: "binary_sensor.a", cameraEntityID: "camera.a", priority: 1)
        ]
        let entities = dictionary([entity("binary_sensor.a", "on"), entity("binary_sensor.b", "on"), entity("camera.a", "streaming"), entity("camera.b", "streaming")])
        store.refresh(entities: entities, preferences: preferences, now: Date(timeIntervalSince1970: 10))
        #expect(store.focusedCamera.association?.cameraEntityID == "camera.a")
        #expect(store.focusedCamera.detectedAt == Date(timeIntervalSince1970: 10))
        store.refresh(entities: entities, preferences: preferences, now: Date(timeIntervalSince1970: 20))
        #expect(store.focusedCamera.detectedAt == Date(timeIntervalSince1970: 10))
        store.stop()
    }

    @Test func preferencesRoundTripAndResetDoNotTouchOtherKeys() {
        let suite = "HomeOverviewTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("dashboard-data", forKey: "dashboard.pages")
        let store = HomeOverviewPreferencesStore(defaults: defaults)
        var changed = store.preferences
        changed.showsEnergy = true
        changed.lightsGroupID = "group.custom"
        changed.includedLightIDs = ["light.extra"]
        changed.excludedLightIDs = ["light.hidden"]
        store.preferences = changed
        let reloaded = HomeOverviewPreferencesStore(defaults: defaults)
        #expect(reloaded.preferences.showsEnergy)
        #expect(reloaded.preferences.lightsGroupID == "group.custom")
        #expect(reloaded.preferences.includedLightIDs == ["light.extra"])
        reloaded.reset()
        #expect(reloaded.preferences == .defaults)
        #expect(defaults.string(forKey: "dashboard.pages") == "dashboard-data")
    }

    @Test func slideshowEditorOrderPersistsWithoutChangingVisibility() throws {
        let suite = "HomeOverviewTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HomeOverviewPreferencesStore(defaults: defaults)
        var expected = store.preferences
        expected.showsSlideHouse = false
        expected.slideOrder.append("future-slide")
        store.preferences = expected

        var reordered = expected.orderedSlides
        reordered.swapAt(0, 1)
        expected.slideOrder = reordered.map(\.rawValue) + ["future-slide"]
        try store.setSlideOrder(reordered)

        #expect(store.preferences == expected)
        #expect(HomeOverviewPreferencesStore(defaults: defaults).preferences == expected)
    }

    @Test func explicitLightsMergeWithGroupDeduplicateAndApplyExclusions() {
        let store = HomeOverviewStore()
        let entities = dictionary([
            entity("group.lights", "on", attributes: ["entity_id": .array([.string("light.a"), .string("light.b")])]),
            entity("light.a", "on"), entity("light.b", "on"), entity("light.c", "on")
        ])
        let summary = store.countSummary(title: "Lumières", groupID: "group.lights", entities: entities, includedIDs: ["light.a", "light.c"], excludedIDs: ["light.b"])
        #expect(summary.entities.map(\.id) == ["light.a", "light.c"])
        #expect(summary.activeCount == 2)
    }

    @Test func tabStatusCapsLightBadgeAndKeepsUnavailableCountOutOfIt() {
        let status = DashboardTabStatus()
        var preferences = HomeOverviewPreferences.defaults
        preferences.lightsGroupID = "group.lights"
        preferences.showsAdditionalOpenings = false
        let lightIDs = (0..<101).map { "light.\($0)" }
        var entities = lightIDs.map { entity($0, "on") }
        entities.append(entity("group.lights", "on", attributes: ["entity_id": .array(lightIDs.map(JSONValue.string))]))
        entities.append(entity(preferences.doorsGroupID, "off", attributes: ["entity_id": .array([])]))
        entities.append(entity(preferences.windowsGroupID, "off", attributes: ["entity_id": .array([])]))
        entities.append(entity(preferences.alarmEntityID, "disarmed"))

        status.refresh(entities: dictionary(entities), preferences: preferences)

        #expect(status.lights.badge == "99+")
        #expect(status.lights.emphasis == .attention)
    }

    @Test func tabSecurityPrioritizesTriggeredOpenUnknownThenNormal() {
        let status = DashboardTabStatus()
        var preferences = HomeOverviewPreferences.defaults
        preferences.showsAdditionalOpenings = false
        let door = "binary_sensor.front"
        let baseGroups = [
            entity(preferences.doorsGroupID, "off", attributes: ["entity_id": .array([.string(door)])]),
            entity(preferences.windowsGroupID, "off", attributes: ["entity_id": .array([])])
        ]

        status.refresh(entities: dictionary(baseGroups + [entity(door, "on"), entity(preferences.alarmEntityID, "triggered")]), preferences: preferences)
        #expect(status.security.emphasis == .critical)
        #expect(status.security.accessibilityLabel == "Sécurité, alarme déclenchée")

        status.refresh(entities: dictionary(baseGroups + [entity(door, "on"), entity(preferences.alarmEntityID, "disarmed")]), preferences: preferences)
        #expect(status.security.emphasis == .attention)
        #expect(status.security.accessibilityLabel == "Sécurité, 1 ouvrant ouvert")

        status.refresh(entities: dictionary(baseGroups + [entity(door, "unknown"), entity(preferences.alarmEntityID, "disarmed")]), preferences: preferences)
        #expect(status.security.emphasis == .unavailable)
        #expect(status.security.badge == nil)

        status.refresh(entities: dictionary(baseGroups + [entity(door, "off"), entity(preferences.alarmEntityID, "disarmed")]), preferences: preferences)
        #expect(status.security.emphasis == .normal)
        #expect(status.security.badge == nil)
    }

    @Test func openingHeadlinesUseExistingGroupsAndRealEntityNames() {
        for (doors, windows, expected) in [(1, 0, "Porte ouverte"), (2, 0, "Portes ouvertes"), (0, 1, "Fenêtre ouverte"), (0, 2, "Fenêtres ouvertes"), (1, 1, "Plusieurs ouvrants ouverts")] {
            var preferences = HomeOverviewPreferences.defaults
            preferences.showsAdditionalOpenings = false
            let doorIDs = (0..<doors).map { "binary_sensor.door_\($0)" }
            let windowIDs = (0..<windows).map { "binary_sensor.window_\($0)" }
            let ids = doorIDs + windowIDs
            let values = dictionary([
                entity(preferences.doorsGroupID, doors > 0 ? "on" : "off", attributes: ["entity_id": .array(doorIDs.map(JSONValue.string))]),
                entity(preferences.windowsGroupID, windows > 0 ? "on" : "off", attributes: ["entity_id": .array(windowIDs.map(JSONValue.string))])
            ] + ids.map { entity($0, "on", attributes: ["friendly_name": .string("Nom HA : " + $0)]) })
            let summary = HomeOverviewStore().openings(preferences: preferences, entities: values)
            let presentation = HomeOpeningPresentation(summary: summary, preferences: preferences, entities: values)
            #expect(presentation.headline == expected)
            #expect(Set(presentation.names) == Set(ids.map { "Nom HA : " + $0 }))
        }
    }

    @Test func openingHeadlinesHandleDeviceClassesUnknownTypesAndUnavailableEntities() {
        let preferences = HomeOverviewPreferences.defaults
        let statuses: [HomeEntityStatus] = [
            .init(id: "binary_sensor.extra", name: "Baie du salon", state: "opening", availability: .available),
            .init(id: "binary_sensor.closed", name: "Fermée", state: "off", availability: .available),
            .init(id: "binary_sensor.missing", name: "Indisponible", state: "on", availability: .unavailable)
        ]
        let summary = HomeCountSummary(title: "Ouvrants", activeCount: 1, inactiveCount: 1, unknownCount: 1, entities: statuses, level: .attention, fallbackState: nil)
        let values = dictionary([entity("binary_sensor.extra", "opening", attributes: ["device_class": .string("window")])])
        let known = HomeOpeningPresentation(summary: summary, preferences: preferences, entities: values)
        #expect(known.headline == "Fenêtre ouverte")
        #expect(known.names == ["Baie du salon"])
        let unknown = HomeOpeningPresentation(summary: summary, preferences: preferences, entities: [:])
        #expect(unknown.headline == "Ouvrant ouvert")
        #expect(unknown.names == ["Baie du salon"])
    }

    private func entity(_ id: String, _ state: String, attributes: [String: JSONValue] = [:]) -> HAEntity {
        HAEntity(entityID: id, state: state, attributes: attributes, lastChanged: nil, lastUpdated: nil, context: nil)
    }
    private func dictionary(_ entities: [HAEntity]) -> [String: HAEntity] { Dictionary(uniqueKeysWithValues: entities.map { ($0.entityID, $0) }) }
}
