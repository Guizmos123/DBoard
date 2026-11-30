import Foundation
import Observation
import Synchronization
import Testing
@testable import Dboard

@MainActor
struct HAObservationTests {
    @Test func entityObservationIsKeyedWhileGlobalReadersStillReceiveChanges() {
        let store = fixture()
        let lightChanges = ChangeCounter()
        let otherLightChanges = ChangeCounter()
        let globalChanges = ChangeCounter()
        let revisions = ChangeCounter()
        withObservationTracking { _ = store.entity(id: "light.a") } onChange: { lightChanges.increment() }
        withObservationTracking { _ = store.entity(id: "light.b") } onChange: { otherLightChanges.increment() }
        withObservationTracking { _ = store.entitiesByID } onChange: { globalChanges.increment() }
        withObservationTracking { _ = store.revision } onChange: { revisions.increment() }

        store.apply(.init(changed: ["sensor.unrelated": HAEntityChange(state: "22")]))
        #expect(lightChanges.count == 0)
        #expect(otherLightChanges.count == 0)
        #expect(globalChanges.count == 1)
        #expect(revisions.count == 1)
        #expect(store.entity(id: "sensor.unrelated")?.state == "22")

        store.apply(.init(changed: ["light.a": HAEntityChange(attributes: ["brightness": .number(128)])]))
        #expect(lightChanges.count == 1)
        #expect(otherLightChanges.count == 0)
        #expect(store.entity(id: "light.a")?.attributes["brightness"] == .number(128))
    }

    @Test func missingEntityAdditionRemovalAndResynchronizationRemainObservable() {
        let store = HAEntityStore()
        let addition = ChangeCounter()
        withObservationTracking { _ = store.entity(id: "light.a") } onChange: { addition.increment() }
        store.replace(with: [entity("light.a", "on")])
        #expect(addition.count == 1)

        let unchanged = ChangeCounter()
        withObservationTracking { _ = store.entity(id: "light.a") } onChange: { unchanged.increment() }
        store.beginSynchronization()
        store.replace(with: [entity("light.a", "on"), entity("sensor.extra", "1")])
        #expect(unchanged.count == 0)
        #expect(store.syncState == .synchronized)

        let removal = ChangeCounter()
        withObservationTracking { _ = store.entity(id: "light.a") } onChange: { removal.increment() }
        store.apply(.init(removed: ["light.a"]))
        #expect(removal.count == 1)
        #expect(store.entity(id: "light.a") == nil)
        #expect(unchanged.count == 1)

        let replacement = ChangeCounter()
        withObservationTracking { _ = store.entity(id: "light.a") } onChange: { replacement.increment() }
        store.replace(with: [entity("light.a", "unavailable")])
        #expect(replacement.count == 1)
        #expect(store.entity(id: "sensor.extra") == nil)
    }

    @Test func unrelatedHAEventsDoNotInvalidateBadgeInputs() {
        let store = fixture()
        let preferences = preferences()
        let before = inputs(store, preferences)
        let changes = ChangeCounter()
        withObservationTracking { _ = inputs(store, preferences) } onChange: { changes.increment() }
        store.apply(.init(changed: ["sensor.unrelated": HAEntityChange(state: "23")]))
        store.apply(.init(added: ["light.unmonitored": entity("light.unmonitored", "on")]))
        #expect(changes.count == 0)
        #expect(inputs(store, preferences) == before)

        // Metadata and brightness can update a card without changing the badge's inputs.
        store.apply(.init(changed: ["light.a": HAEntityChange(attributes: [
            "brightness": .number(200), "friendly_name": .string("Salon")
        ])]))
        #expect(inputs(store, preferences) == before)
    }

    @Test func watchedLightsAndSecurityChangeOnlyTheirOwnBadgeInputs() {
        let store = fixture()
        let preferences = preferences()
        let status = DashboardTabStatus()
        let before = inputs(store, preferences)
        status.refresh(inputs: before)
        #expect(status.lights.badge == nil)
        #expect(status.security.emphasis == .normal)

        let lightChanges = ChangeCounter()
        withObservationTracking { _ = inputs(store, preferences) } onChange: { lightChanges.increment() }
        store.apply(.init(changed: ["light.a": HAEntityChange(state: "on")]))
        #expect(lightChanges.count == 1)
        let lightInput = inputs(store, preferences)
        #expect(lightInput.lights != before.lights)
        #expect(lightInput.security == before.security)
        status.refreshLights(lightInput.lights)
        #expect(status.lights.badge == "1")

        let doorChanges = ChangeCounter()
        withObservationTracking { _ = inputs(store, preferences) } onChange: { doorChanges.increment() }
        store.apply(.init(changed: ["binary_sensor.door": HAEntityChange(state: "on")]))
        #expect(doorChanges.count == 1)
        let doorInput = inputs(store, preferences)
        #expect(doorInput.lights == lightInput.lights)
        #expect(doorInput.security != lightInput.security)
        status.refreshSecurity(doorInput.security)
        #expect(status.security.emphasis == .attention)
        #expect(status.security.accessibilityLabel == "Sécurité, 1 ouvrant ouvert")

        let alarmChanges = ChangeCounter()
        withObservationTracking { _ = inputs(store, preferences) } onChange: { alarmChanges.increment() }
        store.apply(.init(changed: [preferences.alarmEntityID: HAEntityChange(state: "triggered")]))
        #expect(alarmChanges.count == 1)
        status.refreshSecurity(inputs(store, preferences).security)
        #expect(status.security.emphasis == .critical)
    }

    @Test func preferencesAndGroupMembershipUpdateTheObservedScope() {
        let store = fixture()
        var preferences = preferences()
        let initial = inputs(store, preferences)
        preferences.includedLightIDs = ["light.b"]
        preferences.excludedLightIDs = ["light.a"]
        let changed = inputs(store, preferences)
        #expect(changed.lights != initial.lights)
        #expect(changed.security == initial.security)
        let changes = ChangeCounter()
        withObservationTracking { _ = inputs(store, preferences) } onChange: { changes.increment() }
        store.apply(.init(changed: ["light.a": HAEntityChange(state: "on")]))
        #expect(changes.count == 0)
        store.apply(.init(changed: ["light.b": HAEntityChange(state: "on")]))
        #expect(changes.count == 1)
        let status = DashboardTabStatus()
        status.refresh(inputs: inputs(store, preferences))
        #expect(status.lights.badge == "1")

        let beforeWeatherPreference = inputs(store, preferences)
        preferences.showsWeather.toggle()
        #expect(inputs(store, preferences) == beforeWeatherPreference)
        // A group member added by HA is picked up without any new network subscription.
        preferences = self.preferences()
        store.apply(.init(changed: [preferences.lightsGroupID: HAEntityChange(attributes: [
            "entity_id": .array([.string("light.b"), .string("light.missing")])
        ])]))
        status.refresh(inputs: inputs(store, preferences))
        #expect(status.lights.badge == "1")
        let missingChanges = ChangeCounter()
        withObservationTracking { _ = inputs(store, preferences) } onChange: { missingChanges.increment() }
        store.apply(.init(added: ["light.missing": entity("light.missing", "on")]))
        #expect(missingChanges.count == 1)
        status.refresh(inputs: inputs(store, preferences))
        #expect(status.lights.badge == "2")
    }

    @Test func unknownUnavailableAndReconnectPreserveBadgeSemantics() {
        let store = fixture()
        let preferences = preferences()
        let status = DashboardTabStatus()
        for state in ["unknown", "unavailable"] {
            store.apply(.init(changed: [
                "light.a": HAEntityChange(state: state),
                "binary_sensor.door": HAEntityChange(state: state)
            ]))
            status.refresh(inputs: inputs(store, preferences))
            #expect(status.lights.badge == nil)
            #expect(status.lights.emphasis == .unavailable)
            #expect(status.security.emphasis == .unavailable)
        }
        store.markStale()
        store.beginSynchronization()
        store.replace(with: [
            group(preferences.lightsGroupID, ["light.a"]), entity("light.a", "on"),
            group(preferences.doorsGroupID, []), group(preferences.windowsGroupID, []),
            entity(preferences.alarmEntityID, "triggered")
        ])
        status.refresh(inputs: inputs(store, preferences))
        #expect(status.lights.badge == "1")
        #expect(status.security.emphasis == .critical)
    }

    @Test func unrelatedEventsDoNotInvalidateOverviewScopesOrSavedCard() {
        let store = fixture()
        let preferences = preferences()
        let overview = ChangeCounter()
        let savedCard = ChangeCounter()
        withObservationTracking {
            _ = HomeOverviewEntityScope.lights(store, preferences)
            _ = HomeOverviewEntityScope.openings(store, preferences)
            _ = HomeOverviewEntityScope.cameras(store, preferences)
            _ = store.projection(ids: [preferences.alarmEntityID, preferences.weatherEntityID,
                                      preferences.outdoorTemperatureEntityID, preferences.indoorTemperatureEntityID,
                                      preferences.humidityEntityID, preferences.currentPowerEntityID,
                                      preferences.todayEnergyEntityID])
            _ = store.syncState
        } onChange: { overview.increment() }
        withObservationTracking { _ = store.entity(id: "sensor.saved_card") } onChange: { savedCard.increment() }

        store.apply(.init(changed: ["sensor.unrelated": HAEntityChange(state: "24")]))
        store.apply(.init(added: ["sensor.unused": entity("sensor.unused", "1")]))
        store.apply(.init(removed: ["sensor.unused"]))
        #expect(overview.count == 0)
        #expect(savedCard.count == 0)

        store.apply(.init(added: ["sensor.saved_card": entity("sensor.saved_card", "unknown")]))
        #expect(savedCard.count == 1)
        #expect(overview.count == 0)
        store.markStale()
        #expect(overview.count == 1) // Connection freshness is intentionally shared.
    }

    @Test func overviewGroupsRearmWithNewMissingMembersAndDropOldMembers() {
        let store = fixture()
        var preferences = preferences()
        preferences.excludedLightIDs = ["light.b"]
        let membership = ChangeCounter()
        withObservationTracking {
            _ = HomeOverviewEntityScope.lights(store, preferences)
        } onChange: { membership.increment() }
        store.apply(.init(changed: [preferences.lightsGroupID: HAEntityChange(attributes: [
            "entity_id": .array([.string("light.b"), .string("light.missing")])
        ])]))
        #expect(membership.count == 1)

        let members = ChangeCounter()
        withObservationTracking {
            _ = HomeOverviewEntityScope.lights(store, preferences)
        } onChange: { members.increment() }
        store.apply(.init(changed: ["light.a": HAEntityChange(state: "on"),
                                   "light.b": HAEntityChange(state: "on")]))
        #expect(members.count == 0) // Removed member and explicitly excluded member.
        store.apply(.init(added: ["light.missing": entity("light.missing", "unavailable")]))
        #expect(members.count == 1)
        let values = HomeOverviewEntityScope.lights(store, preferences)
        let summary = HomeOverviewStore().countSummary(title: "Lumières", groupID: preferences.lightsGroupID,
            entities: values, includedIDs: preferences.includedLightIDs, excludedIDs: preferences.excludedLightIDs)
        #expect(summary.unknownCount == 1)
        #expect(summary.entities.map(\.id) == ["light.missing"])
    }

    @Test func openingScopesPreserveExplicitMembersMetadataAndMissingGroups() {
        let store = fixture()
        var preferences = preferences()
        preferences.includedDoorIDs = ["binary_sensor.explicit"]
        preferences.showsAdditionalOpenings = true
        preferences.additionalOpeningIDs = ["binary_sensor.extra"]
        let changes = ChangeCounter()
        withObservationTracking {
            _ = HomeOverviewEntityScope.openings(store, preferences)
        } onChange: { changes.increment() }
        store.apply(.init(added: ["binary_sensor.explicit": entity("binary_sensor.explicit", "on")]))
        #expect(changes.count == 1)

        let composition = ChangeCounter()
        withObservationTracking {
            _ = HomeOverviewEntityScope.openings(store, preferences)
        } onChange: { composition.increment() }
        store.apply(.init(changed: [preferences.windowsGroupID: HAEntityChange(attributes: [
            "entity_id": .array([.string("binary_sensor.new_window")])
        ])]))
        #expect(composition.count == 1)
        let arrival = ChangeCounter()
        withObservationTracking { _ = HomeOverviewEntityScope.openings(store, preferences) } onChange: { arrival.increment() }
        store.apply(.init(added: ["binary_sensor.new_window": HAEntity(entityID: "binary_sensor.new_window", state: "on",
            attributes: ["friendly_name": .string("Fenêtre"), "device_class": .string("window")])]))
        #expect(arrival.count == 1)
        let projected = HomeOverviewEntityScope.openings(store, preferences)
        #expect(projected["binary_sensor.new_window"]?.attributes["device_class"] == .string("window"))
        #expect(HomeOverviewStore().openings(preferences: preferences, entities: projected)
            == HomeOverviewStore().openings(preferences: preferences, entities: store.entitiesByID))

        store.apply(.init(removed: [preferences.windowsGroupID]))
        let missingGroup = ChangeCounter()
        withObservationTracking { _ = HomeOverviewEntityScope.openings(store, preferences) } onChange: { missingGroup.increment() }
        store.apply(.init(added: [preferences.windowsGroupID: group(preferences.windowsGroupID, [])]))
        #expect(missingGroup.count == 1)
    }

    @Test func cameraScopeTracksOnlyEnabledAssociationsAndRetainsMotionSemantics() {
        let entities = fixture()
        var preferences = preferences()
        preferences.cameraAssociations = [
            .init(name: "A", motionEntityID: "binary_sensor.motion", cameraEntityID: "camera.a", priority: 0),
            .init(name: "B", motionEntityID: "binary_sensor.disabled", cameraEntityID: "camera.b", isEnabled: false, priority: 1)
        ]
        preferences.defaultCameraID = "camera.a"
        entities.apply(.init(added: ["camera.a": entity("camera.a", "idle"),
                                     "binary_sensor.motion": entity("binary_sensor.motion", "off")]))
        let changes = ChangeCounter()
        withObservationTracking { _ = HomeOverviewEntityScope.cameras(entities, preferences) } onChange: { changes.increment() }
        entities.apply(.init(added: ["camera.b": entity("camera.b", "idle"),
                                     "binary_sensor.disabled": entity("binary_sensor.disabled", "on")]))
        #expect(changes.count == 0)
        let focus = HomeOverviewStore()
        focus.refresh(entities: HomeOverviewEntityScope.cameras(entities, preferences), preferences: preferences)
        #expect(focus.focusedCamera.detectedAt == nil)
        entities.apply(.init(changed: ["binary_sensor.motion": HAEntityChange(state: "on")]))
        #expect(changes.count == 1)
        focus.refresh(entities: HomeOverviewEntityScope.cameras(entities, preferences), preferences: preferences)
        #expect(focus.focusedCamera.isDetection)
        #expect(focus.focusedCamera.association?.cameraEntityID == "camera.a")
        entities.apply(.init(changed: ["camera.a": HAEntityChange(state: "unavailable")]))
        focus.refresh(entities: HomeOverviewEntityScope.cameras(entities, preferences), preferences: preferences)
        #expect(!focus.focusedCamera.isDetection)
        focus.stop()

        preferences.cameraAssociations[0].cameraEntityID = "camera.replacement"
        let replacement = ChangeCounter()
        withObservationTracking { _ = HomeOverviewEntityScope.cameras(entities, preferences) } onChange: { replacement.increment() }
        entities.apply(.init(changed: ["camera.a": HAEntityChange(state: "idle")]))
        #expect(replacement.count == 0)
        entities.apply(.init(added: ["camera.replacement": entity("camera.replacement", "idle")]))
        #expect(replacement.count == 1)
    }

    @Test func overviewScopesAreIndependentAndReconnectPreservesTheirObservation() {
        let store = fixture()
        let preferences = preferences()
        let lights = ChangeCounter()
        let openings = ChangeCounter()
        let cameras = ChangeCounter()
        withObservationTracking { _ = HomeOverviewEntityScope.lights(store, preferences) } onChange: { lights.increment() }
        withObservationTracking { _ = HomeOverviewEntityScope.openings(store, preferences) } onChange: { openings.increment() }
        withObservationTracking { _ = HomeOverviewEntityScope.cameras(store, preferences) } onChange: { cameras.increment() }
        store.apply(.init(changed: ["light.a": HAEntityChange(state: "on")]))
        #expect(lights.count == 1)
        #expect(openings.count == 0)
        #expect(cameras.count == 0)
        store.beginSynchronization()
        store.replace(with: [group(preferences.doorsGroupID, ["binary_sensor.door"]),
                             entity("binary_sensor.door", "unavailable")])
        #expect(openings.count == 1)
        #expect(cameras.count == 0)
    }

    private func inputs(_ store: HAEntityStore, _ preferences: HomeOverviewPreferences) -> DashboardTabStatus.Inputs {
        DashboardTabStatus.inputs(entity: store.entity(id:), preferences: preferences)
    }

    private func preferences() -> HomeOverviewPreferences {
        var preferences = HomeOverviewPreferences.defaults
        preferences.showsAdditionalOpenings = false
        return preferences
    }

    private func fixture() -> HAEntityStore {
        let preferences = preferences()
        let store = HAEntityStore()
        store.replace(with: [
            group(preferences.lightsGroupID, ["light.a"]),
            group(preferences.doorsGroupID, ["binary_sensor.door"]),
            group(preferences.windowsGroupID, ["binary_sensor.window"]),
            entity("light.a", "off"), entity("light.b", "off"),
            entity("binary_sensor.door", "off"), entity("binary_sensor.window", "off"),
            entity(preferences.alarmEntityID, "disarmed"),
            entity("sensor.unrelated", "21")
        ])
        return store
    }

    private func entity(_ id: String, _ state: String) -> HAEntity {
        HAEntity(entityID: id, state: state, attributes: [:])
    }

    private func group(_ id: String, _ members: [String]) -> HAEntity {
        HAEntity(entityID: id, state: "off", attributes: ["entity_id": .array(members.map(JSONValue.string))])
    }
}

private final class ChangeCounter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func increment() { value.withLock { $0 += 1 } }
}
