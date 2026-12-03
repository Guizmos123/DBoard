import Foundation
import Observation
import Synchronization
import Testing
@testable import Dboard

@MainActor
struct HAOperationalEntityScopeTests {
    @Test func outletPreferencesRefreshTheExistingScopeWithoutSwitchDomainExpansion() async throws {
        let suite = "OutletScopeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = HomeOverviewPreferencesStore(defaults: defaults)
        let client = ScopeCommandClient(support: .server)
        client.states = ["switch.coffee": full("switch.coffee", "unavailable"),
                         "switch.unselected": full("switch.unselected", "on"),
                         "switch.lampe_led": full("switch.lampe_led", "off"),
                         "sensor.coffee_power": full("sensor.coffee_power", "12.5"),
                         "sensor.unselected_power": full("sensor.unselected_power", "50")]
        let store = HAEntityStore()
        let coordinator = EntitySyncCoordinator(client: client, store: store, catalog: EntityCatalog(), scope: {
            HAOperationalEntityScope.configured(preferences: preferences.preferences, pages: [])
        })
        coordinator.start()
        defer { coordinator.stop() }
        try await eventually { store.syncState == .synchronized }
        #expect(store.entity(id: "switch.coffee") == nil)
        preferences.preferences.outletPowerAssociations = [
            "switch.coffee": .init(sensorID: "sensor.coffee_power", isAutomatic: false),
            "switch.unselected": .init(sensorID: "sensor.unselected_power", isAutomatic: false)
        ]
        preferences.preferences.selectedOutletIDs = ["switch.coffee", "switch.coffee"]
        try await eventually {
            store.entity(id: "switch.coffee")?.state == "unavailable"
                && store.entity(id: "sensor.coffee_power")?.state == "12.5"
        }
        client.emit(id: "sensor.coffee_power", state: "13")
        try await eventually { store.entity(id: "sensor.coffee_power")?.state == "13" }
        #expect(store.entity(id: "sensor.unselected_power") == nil)
        #expect(!coordinator.filter.resolvedScope!.domains.contains("sensor"))
        #expect(preferences.preferences.configuredOutletIDs == ["switch.coffee"])
        #expect(!coordinator.filter.resolvedScope!.domains.contains("switch"))
        #expect(store.entity(id: "switch.unselected") == nil)
        preferences.preferences.selectedOutletIDs = []
        try await eventually { store.entity(id: "switch.coffee") == nil && store.entity(id: "sensor.coffee_power") == nil }
        #expect(store.entity(id: "switch.lampe_led") != nil) // Still required by Lights.
    }

    @Test func outletPowerAssociationUsesDeviceIdentityAndRejectsAmbiguity() throws {
        let catalog = EntityCatalog()
        func entry(_ id: String, device: String) -> EntityCatalogEntry {
            .init(entityID: id, deviceID: device, areaID: nil, name: nil, originalName: nil,
                  category: nil, hidden: nil, disabled: nil, platform: nil)
        }
        func sensor(_ id: String, state: String = "0.0125", unit: String = "kW", deviceClass: String = "power") -> HAEntity {
            .init(entityID: id, state: state, attributes: [
                "unit_of_measurement": .string(unit), "device_class": .string(deviceClass)
            ])
        }

        let power = sensor("sensor.watts")
        let energy = sensor("sensor.coffee_energy", unit: "Wh", deviceClass: "energy")
        let unrelated = sensor("sensor.coffee_power")
        let second = sensor("sensor.second")
        let entries = [entry("switch.coffee", device: "a"), entry(power.id, device: "a"),
                       entry(energy.id, device: "a"), entry(unrelated.id, device: "b"), entry(second.id, device: "a")]
        var entities = Dictionary(uniqueKeysWithValues: [power, energy, unrelated].map { ($0.id, $0) })
        catalog.reconcile(registryEntries: entries, entities: Array(entities.values))
        var preferences = HomeOverviewPreferences.defaults
        preferences.selectedOutletIDs = ["switch.coffee"]

        let automatic = catalog.resolveOutletPower(in: preferences, entities: entities)
        #expect(automatic["switch.coffee"] == .init(sensorID: power.id, isAutomatic: true))
        #expect(OutletPowerAssociation.watts(from: power) == 12.5)
        #expect(OutletPowerAssociation.watts(from: energy) == nil)
        #expect(OutletPowerAssociation.watts(from: sensor("sensor.zero", state: "0", unit: "W")) == 0)
        #expect(OutletPowerAssociation.watts(from: sensor("sensor.unavailable", state: "unavailable")) == nil)

        preferences.outletPowerAssociations = automatic
        entities[second.id] = second
        #expect(catalog.resolveOutletPower(in: preferences, entities: entities).isEmpty)
        preferences.outletPowerAssociations["switch.coffee"] = .init(sensorID: unrelated.id, isAutomatic: false)
        #expect(catalog.resolveOutletPower(in: preferences, entities: entities) == preferences.outletPowerAssociations)
        let data = try JSONEncoder().encode(preferences)
        #expect(try JSONDecoder().decode(HomeOverviewPreferences.self, from: data).outletPowerAssociations == preferences.outletPowerAssociations)
    }

    @Test func configuredScopeIncludesIndirectFixedSourcesAndOnlyActivityDomains() {
        var preferences = HomeOverviewPreferences.defaults
        preferences.weatherEntityID = "weather.ozan"
        preferences.mediaPlayerEntityID = "media_player.custom"
        preferences.cameraAssociations = [.init(name: "A", motionEntityID: "binary_sensor.custom_motion", cameraEntityID: "camera.custom", priority: 0)]
        let page = DashboardPage(id: "test", title: "Test", icon: .system("house"), order: 0, isVisible: true,
            kind: .custom, sections: [.init(id: "test", title: "Test", order: 0,
                cards: [.init(type: .sensor, size: .oneByOne, entityIDs: ["sensor.card", "sensor.unused_card_reference"])])])
        let scope = HAOperationalEntityScope.configured(preferences: preferences, pages: [page], retainedIDs: ["script.pending"])
        for id in ["sun.sun", "sensor.ozan_next_rain", "sensor.ozan_freeze_chance", "sensor.01_weather_alert",
                   "group.porte", "group.fenetre", "alarm_control_panel.alarmo", "cover.portail", "cover.porte_garage",
                   "input_boolean.bal", "sensor.bal_last_changed", "sensor.card", "script.pending", "media_player.custom",
                   "camera.custom", "binary_sensor.custom_motion", "sensor.megane_batterie", "sensor.temperature_louis",
                   "sensor.inverter_705000042532_temperature", "sensor.batterie_portail", "light.ruban_led"] {
            #expect(scope.roots.contains(id), "Missing dependency: \(id)")
        }
        #expect(scope.domains == ["update", "calendar"])
        #expect(!scope.roots.contains("sensor.unused"))
        #expect(!scope.roots.contains("sensor.unused_card_reference"))
        preferences.lightsGroupID = "group.custom_lights"
        let custom = HAOperationalEntityScope.configured(preferences: preferences, pages: [])
        #expect(custom.roots.contains("group.custom_lights"))
        #expect(!custom.roots.contains("group.lumiere_2"))
        preferences.weatherEntityID = "weather.other"
        let other = HAOperationalEntityScope.configured(preferences: preferences, pages: [])
        #expect(!other.roots.contains("sensor.ozan_next_rain"))
    }

    @Test func burstOf18000UnusedEventsNeverMutatesTheOperationalStore() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"])
        fixture.client.states = ["sensor.used": full("sensor.used", "1")]
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        fixture.coordinator.filter.setDiagnosticsEnabled(true)
        let revision = fixture.store.revision
        for index in 0..<18_000 {
            fixture.client.emit(id: "sensor.unused_\(index)", state: "99")
            if index.isMultiple(of: 32) { await Task.yield() }
        }
        #expect(fixture.store.revision == revision)
        #expect(fixture.store.count == 1)
        let ignored = fixture.coordinator.filter.diagnostics
        // Server-filtered traffic is absent from the simulated transport; exercise
        // the exact local gate too, including malformed business payloads.
        let local = fixture.coordinator.filter
        await Task.detached {
            for index in 0..<18_000 {
                #expect(local.compact(.object(["c": .object(["sensor.unused_\(index)": .string("invalid business state")])]), initial: false) == nil)
            }
        }.value
        #expect(local.diagnostics.ignored == 18_000)
        #expect(local.diagnostics.decoded == ignored.decoded)
        #expect(local.diagnostics.applied == ignored.applied)
        #expect(fixture.store.revision == revision)
        fixture.client.emit(id: "sensor.used", state: "2")
        #expect(fixture.store.entity(id: "sensor.used")?.state == "2")
        #expect(local.diagnostics.decoded == 1)
        #expect(local.diagnostics.applied == 1)
        #expect(local.diagnostics.operationalEntities == 1)
        fixture.stop()
    }

    @Test func compactGroupExpansionMembershipRemovalAndMissingArrivalRemainLive() async throws {
        let fixture = ScopeFixture(ids: ["group.used"])
        fixture.client.states = [
            "group.used": full("group.used", "on", members: ["group.nested", "light.missing"]),
            "group.nested": full("group.nested", "on", members: ["light.a"]),
            "light.a": full("light.a", "off"), "light.b": full("light.b", "on"),
            "sensor.unused": full("sensor.unused", "bad")
        ]
        fixture.start()
        try await eventually { fixture.store.entity(id: "light.a") != nil && fixture.store.syncState == .synchronized }
        #expect(fixture.store.count == 3)
        #expect(fixture.coordinator.filter.requiredIDs.contains("light.missing"))
        fixture.client.emit(id: "light.missing", state: "unavailable")
        #expect(fixture.store.entity(id: "light.missing")?.availability == .unavailable)
        fixture.client.emit(id: "group.used", state: "on", members: ["light.b"])
        try await eventually { fixture.store.entity(id: "light.b")?.state == "on" && fixture.store.entity(id: "light.a") == nil }
        #expect(fixture.store.entity(id: "group.nested") == nil)
        #expect(fixture.store.entity(id: "light.missing") == nil)
        let revision = fixture.store.revision
        fixture.client.emit(id: "light.a", state: "on")
        #expect(fixture.store.revision == revision)
        #expect(fixture.client.maximumCompactStreams <= 2)
        fixture.stop()
    }

    @Test func groupChangingAgainDuringBootstrapCannotPublishAPatchAsAnEmptySnapshot() async throws {
        let fixture = ScopeFixture(ids: ["group.used"])
        fixture.client.states = ["group.used": scopeFullState("group.used", "on", members: ["light.a"]),
                                 "light.a": scopeFullState("light.a", "on")]
        fixture.client.afterCompactInitial = { client in
            client.states["group.used"] = scopeFullState("group.used", "off", members: [])
            for handler in client.callbacks() {
                handler(.object(["c": .object(["group.used": .object(["+": .object([
                    "s": .string("off"), "a": .object(["entity_id": .array([])])
                ])])])]))
            }
        }
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        #expect(fixture.store.entity(id: "group.used")?.state == "off")
        #expect(fixture.store.count == 1)
        #expect(fixture.client.compactPayloads.count == 2)
        fixture.stop()
    }

    @Test func configurationAddsAndRemovesRootsAndPendingCommandsPinTargets() async throws {
        let fixture = ScopeFixture(ids: ["light.a"])
        fixture.client.states = ["light.a": full("light.a", "off"), "light.b": full("light.b", "on")]
        fixture.start()
        try await eventually { fixture.store.entity(id: "light.a") != nil }
        fixture.store.retainDependency("light.a")
        fixture.selection.ids = ["light.b"]
        try await eventually { fixture.store.entity(id: "light.b") != nil }
        #expect(fixture.store.entity(id: "light.a") != nil)
        fixture.store.releaseDependency("light.a")
        try await eventually { fixture.store.entity(id: "light.a") == nil }
        #expect(fixture.store.entity(id: "light.b")?.state == "on")
        fixture.stop()
    }

    @Test func preparedOldScopeFrameCannotReinsertAnEntityAfterConfigurationChanged() async throws {
        let fixture = ScopeFixture(ids: ["sensor.old"])
        fixture.client.states = ["sensor.old": scopeFullState("sensor.old", "1"), "sensor.new": scopeFullState("sensor.new", "1")]
        fixture.start()
        try await eventually { fixture.store.entity(id: "sensor.old") != nil }
        fixture.client.holdPreparedLiveFrames = true
        fixture.client.emit(id: "sensor.old", state: "2")
        #expect(fixture.client.preparedLiveFrames.count == 1)
        fixture.client.holdsCompactAcknowledgement = true
        fixture.selection.ids = ["sensor.new"]
        try await eventually { fixture.client.pendingCompactAcknowledgement != nil && fixture.store.entity(id: "sensor.new") != nil }
        let revision = fixture.store.revision
        let delayed = fixture.client.preparedLiveFrames.removeFirst()
        delayed()
        #expect(fixture.store.entity(id: "sensor.old") == nil)
        #expect(fixture.store.revision == revision)
        let acknowledgement = fixture.client.pendingCompactAcknowledgement
        fixture.client.pendingCompactAcknowledgement = nil
        acknowledgement?.resume()
        try await eventually { fixture.client.activeCount == 1 }
        fixture.stop()
    }

    @Test func renewedSnapshotRemovesPreviouslyAvailableEntitiesThatAreNowAbsent() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"])
        fixture.client.states = ["sensor.used": scopeFullState("sensor.used", "on")]
        fixture.start()
        try await eventually { fixture.store.entity(id: "sensor.used") != nil }
        // Simulate a deletion/read-permission change while the selection is renewed.
        fixture.client.states.removeValue(forKey: "sensor.used")
        fixture.client.states["sensor.added"] = scopeFullState("sensor.added", "off")
        fixture.selection.ids.insert("sensor.added")
        try await eventually { fixture.store.entity(id: "sensor.added") != nil }
        #expect(fixture.store.entity(id: "sensor.used") == nil)
        fixture.stop()
    }

    @Test func serverSchemaRejectionUsesLocalCompactFilteringAndStillHydratesNewRoots() async throws {
        let fixture = ScopeFixture(ids: ["sensor.a"], support: .local)
        fixture.client.states = ["sensor.a": full("sensor.a", "1"), "sensor.b": full("sensor.b", "2"),
                                 "sensor.unused": full("sensor.unused", "3")]
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        #expect(fixture.store.count == 1)
        #expect(fixture.client.compactPayloads.contains { $0["include"] != nil })
        #expect(fixture.client.compactPayloads.contains { $0.isEmpty })
        fixture.coordinator.filter.setDiagnosticsEnabled(true)
        let revision = fixture.store.revision
        for _ in 0..<500 { fixture.client.emit(id: "sensor.unused", state: "4") }
        #expect(fixture.store.revision == revision)
        #expect(fixture.coordinator.filter.diagnostics.ignored == 500)
        fixture.selection.ids.insert("sensor.b")
        try await eventually { fixture.store.entity(id: "sensor.b")?.state == "2" }
        fixture.stop()
    }

    @Test func fallbackUnusedBurstDoesNotDecodeMutateOrReloadTheOperationalStore() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"], support: .fallback)
        fixture.client.states = ["sensor.used": scopeFullState("sensor.used", "1")]
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        fixture.coordinator.filter.setDiagnosticsEnabled(true)
        let revision = fixture.store.revision
        let snapshots = fixture.client.snapshotRequests
        for index in 0..<18_000 {
            fixture.client.emit(id: "sensor.unused", state: String(index))
            if index.isMultiple(of: 32) { await Task.yield() }
        }
        #expect(fixture.store.revision == revision)
        #expect(fixture.store.count == 1)
        #expect(fixture.client.snapshotRequests == snapshots)
        let diagnostics = fixture.coordinator.filter.diagnostics
        #expect(diagnostics.received == 18_000)
        #expect(diagnostics.ignored == 18_000)
        #expect(diagnostics.decoded == 0)
        #expect(diagnostics.applied == 0)
        #expect(diagnostics.operationalEntities == 1)
        fixture.stop()
    }

    @Test func fallbackFencePreventsRollbackAndReplaysPostSnapshotEventsInOrder() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"], support: .fallback)
        fixture.client.states = ["sensor.used": full("sensor.used", "initial"), "sensor.unused": full("sensor.unused", "1")]
        fixture.client.beforeSnapshot = { client in client.emit(id: "sensor.used", state: "before") }
        fixture.client.afterSnapshot = { client in
            client.emit(id: "sensor.used", state: "after-1")
            client.emit(id: "sensor.used", state: "after-2")
        }
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        #expect(fixture.store.entity(id: "sensor.used")?.state == "after-2")
        #expect(fixture.store.entity(id: "sensor.unused") == nil)
        fixture.client.emit(id: "sensor.used", state: "live")
        #expect(fixture.store.entity(id: "sensor.used")?.state == "live")
        fixture.selection.ids.insert("sensor.added")
        fixture.client.emit(id: "sensor.added", state: "fresh")
        try await eventually { fixture.store.entity(id: "sensor.added")?.state == "fresh" }
        fixture.stop()
    }

    @Test func fallbackSnapshotDoesNotRollBackToAnOlderBufferedState() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"], support: .fallback)
        fixture.client.beforeSnapshot = { client in
            client.emit(id: "sensor.used", state: "old-buffered")
            client.states["sensor.used"] = scopeFullState("sensor.used", "snapshot-current")
        }
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        #expect(fixture.store.entity(id: "sensor.used")?.state == "snapshot-current")
        fixture.stop()
    }

    @Test func closingCatalogueDuringHandshakeUnsubscribesItsLateAcknowledgement() async throws {
        let client = ScopeCommandClient(support: .server)
        client.holdsCompactAcknowledgement = true
        client.states = ["sensor.unused": scopeFullState("sensor.unused", "1")]
        let catalog = HAEntityCatalogAccess(client: client, catalog: EntityCatalog())
        let owner = UUID()
        catalog.acquire(owner)
        try await eventually { client.pendingCompactAcknowledgement != nil }
        catalog.release(owner)
        let acknowledgement = client.pendingCompactAcknowledgement
        client.pendingCompactAcknowledgement = nil
        acknowledgement?.resume()
        try await eventually { client.activeCount == 0 }
    }

    @Test func fallbackRefreshPreservesTransitionsOnBothSidesOfItsSnapshot() async throws {
        let fixture = ScopeFixture(ids: ["binary_sensor.motion"], support: .fallback)
        fixture.client.states = ["binary_sensor.motion": scopeFullState("binary_sensor.motion", "off")]
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        var seen: [String] = []
        let observer = fixture.store.addDiagnosticObserver(entityID: "binary_sensor.motion") { if let entity = $0 { seen.append(entity.state) } }
        fixture.client.beforeSnapshot = { client in
            client.emit(id: "binary_sensor.motion", state: "on")
            client.emit(id: "binary_sensor.motion", state: "off")
        }
        fixture.client.afterSnapshot = { client in
            client.emit(id: "binary_sensor.motion", state: "on")
            client.emit(id: "binary_sensor.motion", state: "off")
        }
        fixture.selection.ids.insert("sensor.new_dependency")
        try await eventually { fixture.client.snapshotRequests == 2 && seen.count == 4 }
        #expect(seen == ["on", "off", "on", "off"])
        fixture.store.removeDiagnosticObserver(entityID: "binary_sensor.motion", token: observer)
        fixture.stop()
    }

    @Test func fallbackGroupsAndActivityDomainsKeepTheirDynamicDiscovery() async throws {
        let fixture = ScopeFixture(ids: ["group.used"], domains: ["calendar", "update"], support: .fallback)
        fixture.client.states = ["group.used": full("group.used", "on", members: ["light.a"]),
                                 "light.a": full("light.a", "on"), "light.b": full("light.b", "unknown")]
        fixture.start()
        try await eventually { fixture.store.entity(id: "light.a") != nil }
        fixture.client.emit(id: "group.used", state: "on", members: ["light.b"])
        try await eventually { fixture.store.entity(id: "light.b")?.availability == .unknown }
        #expect(fixture.store.entity(id: "light.a") == nil)
        fixture.client.emit(id: "calendar.new", state: "off")
        fixture.client.emit(id: "update.new", state: "on")
        #expect(fixture.store.entity(id: "calendar.new") != nil)
        #expect(fixture.store.entity(id: "update.new") != nil)
        fixture.stop()
    }

    @Test func reconnectRejectsOldCallbacksAndRebuildsMembershipFromFreshSnapshot() async throws {
        let fixture = ScopeFixture(ids: ["group.used"])
        fixture.client.states = ["group.used": full("group.used", "on", members: ["light.old"]), "light.old": full("light.old", "on")]
        fixture.start()
        try await eventually { fixture.store.entity(id: "light.old") != nil }
        let oldHandlers = fixture.client.callbacks()
        fixture.client.disconnect()
        try await eventually { fixture.store.syncState == .stale }
        fixture.client.states = ["group.used": full("group.used", "off", members: ["light.new"]), "light.new": full("light.new", "off")]
        fixture.client.reconnect()
        try await eventually { fixture.store.syncState == .synchronized && fixture.store.entity(id: "light.new") != nil }
        for handler in oldHandlers { handler(.object(["a": .object(["light.old": .object(["s": .string("on")])])])) }
        for handler in oldHandlers {
            handler(.object(["a": .object(["group.used": .object(["s": .string("on"),
                "a": .object(["entity_id": .array([.string("light.old")])])])])]))
        }
        #expect(fixture.store.entity(id: "light.old") == nil)
        #expect(fixture.store.entity(id: "light.new")?.state == "off")
        #expect(fixture.coordinator.filter.requiredIDs.contains("light.new"))
        #expect(!fixture.coordinator.filter.requiredIDs.contains("light.old"))
        fixture.stop()
    }

    @Test func catalogueAccessKeepsAllSourcesSeparateAndReferenceCountsOwners() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"])
        fixture.client.states = ["sensor.used": full("sensor.used", "1"), "sensor.selector": full("sensor.selector", "2")]
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        let catalog = HAEntityCatalogAccess(client: fixture.client, catalog: EntityCatalog())
        let one = UUID(), two = UUID()
        catalog.acquire(one); catalog.acquire(two)
        try await eventually { catalog.store.count == 2 }
        #expect(fixture.store.count == 1)
        catalog.release(one)
        fixture.client.emit(id: "sensor.selector", state: "3")
        #expect(catalog.store.entity(id: "sensor.selector")?.state == "3")
        #expect(fixture.store.entity(id: "sensor.selector") == nil)
        catalog.release(two)
        try await eventually { fixture.client.activeCount == 1 }
        fixture.stop()
    }

    @Test func coldStartAndReconnectNeverLoadUnrequestedCatalogue() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"])
        fixture.client.states = ["sensor.used": full("sensor.used", "1"), "sensor.other": full("sensor.other", "2")]
        let access = HAEntityCatalogAccess(client: fixture.client, catalog: EntityCatalog(), operationalStore: fixture.store)
        fixture.start()
        try await eventually { fixture.store.syncState == .synchronized }
        #expect(fixture.client.registryRequests == 0)
        #expect(fixture.client.compactPayloads.allSatisfy { $0["include"] != nil })
        #expect(access.store.count == 0)
        fixture.client.disconnect(); fixture.client.reconnect()
        try await eventually { fixture.store.sessionID == fixture.client.activeSessionID && fixture.store.syncState == .synchronized }
        #expect(fixture.client.registryRequests == 0)
        #expect(access.store.count == 0)
        fixture.stop()
    }

    @Test func catalogueWaitsForOperationalSnapshotAndSharesConcurrentDemand() async throws {
        let client = ScopeCommandClient(support: .server)
        client.states = ["light.a": full("light.a", "on")]
        let operational = HAEntityStore()
        let access = HAEntityCatalogAccess(client: client, catalog: EntityCatalog(), operationalStore: operational)
        let first = UUID(), second = UUID()
        access.acquire(first); access.acquire(first); access.acquire(second)
        for _ in 0..<30 { await Task.yield() }
        #expect(client.registryRequests == 0)
        #expect(client.compactPayloads.isEmpty)
        // A synchronized store from a different session cannot release the gate.
        operational.beginSynchronization(session: UUID())
        operational.replace(prepared: [:])
        for _ in 0..<30 { await Task.yield() }
        #expect(client.registryRequests == 0)
        operational.beginSynchronization(session: client.activeSessionID)
        operational.replace(prepared: [:])
        try await eventually { access.lastKnownCount == 1 }
        #expect(client.registryRequests == 1)
        #expect(client.compactPayloads.count == 1)
        let browser = try await access.search(.init())
        let picker = try await access.search(.init(domains: ["light"], style: .picker))
        #expect(browser.items.map(\.id) == ["light.a"])
        #expect(picker.items.map(\.id) == ["light.a"])
        let revision = access.indexRevision
        for value in 0..<1000 { client.emit(id: "light.a", state: "\(value)") }
        for _ in 0..<30 { await Task.yield() }
        #expect(access.indexRevision == revision)
        access.store.apply(.init(changed: ["light.a": .init(attributes: ["icon": .string("mdi:lightbulb")])]))
        for _ in 0..<30 { await Task.yield() }
        #expect(access.indexRevision == revision)
        #expect(access.store.entity(id: "light.a")?.state == "999")
        access.release(first)
        #expect(access.store.count == 1)
        access.release(second)
        #expect(access.store.count == 0)
        #expect(access.lastKnownCount == 1)
        #expect(access.store.lastSuccessfulSync == nil)
        try await eventually { client.activeCount == 0 }
        access.acquire(first)
        try await eventually { access.lastKnownCount == 1 && client.registryRequests == 2 }
        #expect(access.store.entity(id: "light.a")?.state == "999")
        access.release(first)
    }

    @Test func catalogueReconnectInvalidatesOldIndexAndWaitsForNewOperationalSession() async throws {
        let client = ScopeCommandClient(support: .server)
        let operational = HAEntityStore()
        operational.beginSynchronization(session: client.activeSessionID)
        operational.replace(prepared: [:])
        client.states = ["sensor.old_server": full("sensor.old_server", "1")]
        let access = HAEntityCatalogAccess(client: client, catalog: EntityCatalog(), operationalStore: operational)
        let owner = UUID()
        access.acquire(owner)
        try await eventually { access.lastKnownCount == 1 }
        #expect(try await access.search(.init()).items.map(\.id) == ["sensor.old_server"])
        let generation = access.cacheGeneration
        let oldCallbacks = client.callbacks()
        client.disconnect(); client.reconnect()
        client.states = ["sensor.new_server": full("sensor.new_server", "2")]
        try await eventually { access.cacheGeneration != generation && access.store.count == 0 }
        for _ in 0..<30 { await Task.yield() }
        #expect(client.registryRequests == 1)
        #expect(access.lastKnownCount == 0)
        for callback in oldCallbacks { callback(.object(["a": .object(["sensor.old_server": .object(["s": .string("late")])])])) }
        #expect(access.store.count == 0)
        operational.beginSynchronization(session: client.activeSessionID)
        operational.replace(prepared: [:])
        try await eventually { access.lastKnownCount == 1 && client.registryRequests == 2 }
        #expect(try await access.search(.init()).items.map(\.id) == ["sensor.new_server"])
        access.release(owner)
    }

    @Test(arguments: [ScopeCommandClient.Support.server, .fallback])
    private func catalogueSearchTracksInventoryNamesAndFallback(support: ScopeCommandClient.Support) async throws {
        let client = ScopeCommandClient(support: support)
        client.states = ["light.a": full("light.a", "unavailable")]
        let access = HAEntityCatalogAccess(client: client, catalog: EntityCatalog())
        let owner = UUID()
        access.acquire(owner)
        try await eventually { access.lastKnownCount == 1 }
        _ = try await access.search(.init())
        let oldRevision = access.indexRevision
        access.store.apply(.init(changed: ["light.a": .init(attributes: ["friendly_name": .string("Étage")])]))
        try await eventually { access.indexRevision != oldRevision }
        let named = try await access.search(.init(text: "etage", domains: ["light"], style: .picker))
        #expect(named.items.map(\.id) == ["light.a"])
        #expect(access.store.entity(id: "light.a")?.availability == .unavailable)
        access.store.apply(.init(added: ["camera.b": .init(entityID: "camera.b", state: "idle", attributes: [:])], removed: ["light.a"]))
        let nameRevision = access.indexRevision
        try await eventually { access.indexRevision != nameRevision }
        async let browser = access.search(HACatalogSearchRequest())
        async let picker = access.search(HACatalogSearchRequest(domains: ["camera"], style: .picker))
        let (browserResult, pickerResult) = try await (browser, picker)
        #expect(browserResult.items.map(\.id) == ["camera.b"])
        #expect(pickerResult.items.map(\.id) == ["camera.b"])
        #expect(browserResult.domains == ["camera"])
        #expect(client.registryRequests == 1)
        access.release(owner)
    }

    @Test func terminalOperationalFailureStillAllowsSelectorsToRepairConfiguration() async throws {
        let client = ScopeCommandClient(support: .server)
        client.states = ["light.replacement": full("light.replacement", "off")]
        let operational = HAEntityStore()
        operational.beginSynchronization(session: client.activeSessionID)
        let access = HAEntityCatalogAccess(client: client, catalog: EntityCatalog(), operationalStore: operational)
        let owner = UUID()
        access.acquire(owner)
        for _ in 0..<20 { await Task.yield() }
        #expect(client.registryRequests == 0)
        operational.markFailed("Synchronisation impossible")
        try await eventually { access.lastKnownCount == 1 }
        #expect(try await access.search(.init(domains: ["light"], style: .picker)).items.map(\.id) == ["light.replacement"])
        access.release(owner)
    }

    @Test func closingCatalogueDuringRegistryLoadRejectsItsLateResult() async throws {
        let client = ScopeCommandClient(support: .server)
        client.holdsRegistry = true
        let access = HAEntityCatalogAccess(client: client, catalog: EntityCatalog())
        let owner = UUID()
        access.acquire(owner)
        try await eventually { client.pendingRegistry != nil }
        access.release(owner)
        let pending = client.pendingRegistry
        client.pendingRegistry = nil
        pending?.resume()
        for _ in 0..<30 { await Task.yield() }
        #expect(client.compactPayloads.isEmpty)
        #expect(access.store.count == 0)
        #expect(access.lastKnownCount == 0)
    }

    @Test func catalogueCancelledBeforeOperationalReadinessDoesNotStartLater() async throws {
        let client = ScopeCommandClient(support: .server)
        let operational = HAEntityStore()
        let access = HAEntityCatalogAccess(client: client, catalog: EntityCatalog(), operationalStore: operational)
        let owner = UUID()
        access.acquire(owner)
        for _ in 0..<20 { await Task.yield() }
        access.release(owner)
        operational.beginSynchronization(session: client.activeSessionID)
        operational.replace(prepared: [:])
        for _ in 0..<30 { await Task.yield() }
        #expect(client.registryRequests == 0)
        #expect(client.compactPayloads.isEmpty)
    }

    @Test func permissionFailureNeverBroadensTheSubscription() async throws {
        let fixture = ScopeFixture(ids: ["sensor.used"], support: .denied)
        fixture.start()
        try await eventually { if case .failed = fixture.store.syncState { return true }; return false }
        #expect(fixture.client.compactPayloads.count == 1)
        #expect(fixture.client.eventSubscriptions == 0)
        fixture.stop()
    }

    @Test func diagnosticsAreDisabledByDefaultAndCompactPatchesPreserveSecurityContext() throws {
        let filter = HAOperationalEntityFilter(scope: .init(roots: ["alarm_control_panel.alarmo"], domains: []))
        let input: JSONValue = .object(["a": .object(["alarm_control_panel.alarmo": .object([
            "s": .string("disarmed"), "a": .object(["code_format": .string("number"), "code_arm_required": .bool(true)]),
            "c": .object(["id": .string("ctx"), "user_id": .string("user")])
        ])])])
        let store = HAEntityStore()
        store.apply(try HAEntityDecoder.compactDelta(from: #require(filter.compact(input, initial: true))))
        let patch: JSONValue = .object(["c": .object(["alarm_control_panel.alarmo": .object([
            "+": .object(["s": .string("armed_away"), "c": .object(["parent_id": .string("parent")])]),
            "-": .object(["a": .array([.string("code_format")])])
        ])])])
        store.apply(try HAEntityDecoder.compactDelta(from: #require(filter.compact(patch, initial: false))))
        #expect(store.entity(id: "alarm_control_panel.alarmo")?.context?.id == "ctx")
        #expect(store.entity(id: "alarm_control_panel.alarmo")?.context?.parentID == "parent")
        #expect(store.entity(id: "alarm_control_panel.alarmo")?.attributes["code_format"] == nil)
        #expect(store.entity(id: "alarm_control_panel.alarmo")?.attributes["code_arm_required"] == .bool(true))
        #expect(filter.diagnostics == HAEntityFilterDiagnostics())
    }

    @Test func realRouterRejectsUnusedPayloadsBeforeMainActorAndLeavesAlarmoUntouched() async throws {
        let router = WebSocketMessageRouter()
        let transport = ScopeWireTransport()
        let session = UUID()
        await router.beginSession(session)
        let filter = HAOperationalEntityFilter(scope: .init(roots: ["sensor.used"], domains: []))
        filter.setDiagnosticsEnabled(true)
        var stateCallbacks = 0
        var alarmCallbacks = 0
        let stateRequest = Task { try await router.requestFiltered(type: "subscribe_entities", transport: transport,
            session: session, timeout: .seconds(2), eventFilter: { filter.compact($0, initial: false) },
            eventHandler: { _ in stateCallbacks += 1 }) }
        try await eventually { transport.id(for: "subscribe_entities") != nil }
        let stateID = try #require(transport.id(for: "subscribe_entities"))
        await router.route(text: scopeWireResult(stateID), session: session)
        _ = try await stateRequest.value
        let alarmRequest = Task { try await router.request(type: "alarmo", transport: transport,
            session: session, timeout: .seconds(2), eventHandler: { _ in alarmCallbacks += 1 }) }
        try await eventually { transport.id(for: "alarmo") != nil }
        let alarmID = try #require(transport.id(for: "alarmo"))
        await router.route(text: scopeWireResult(alarmID), session: session)
        _ = try await alarmRequest.value
        for _ in 0..<100 {
            await router.route(text: scopeWireEvent(stateID, .object(["a": .object(["sensor.unused": .string("malformed")])])), session: session)
        }
        #expect(stateCallbacks == 0)
        #expect(filter.diagnostics.ignored == 100)
        await router.route(text: scopeWireEvent(alarmID, .object(["event_type": .string("alarmo_failed_to_arm")])), session: session)
        #expect(alarmCallbacks == 1)
        await router.route(text: scopeWireEvent(stateID, .object(["a": .object(["sensor.used": .object(["s": .string("on")])])])), session: session)
        #expect(stateCallbacks == 1)
        let before = filter.diagnostics
        await router.beginSession(UUID())
        await router.route(text: scopeWireEvent(stateID, .object(["a": .object(["sensor.used": .object(["s": .string("old")])])])), session: session)
        #expect(filter.diagnostics == before)
    }

    @Test func realRouterFiltersSnapshotBeforeReturningItsCommandResult() async throws {
        let router = WebSocketMessageRouter()
        let transport = ScopeWireTransport()
        let session = UUID()
        await router.beginSession(session)
        let filter = HAOperationalEntityFilter(scope: .init(roots: ["sensor.used"], domains: []))
        let request = Task { try await router.requestFiltered(type: "get_states", transport: transport,
            session: session, timeout: .seconds(2), resultFilter: { filter.snapshot($0) }) }
        try await eventually { transport.id(for: "get_states") != nil }
        let id = try #require(transport.id(for: "get_states"))
        let result = JSONValue.object(["id": .number(Double(id)), "type": .string("result"), "success": .bool(true),
            "result": .array([scopeFullState("sensor.used", "on"), .object(["entity_id": .string("sensor.unused"), "state": .number(0)])])])
        await router.route(text: scopeWireText(result), session: session)
        let response = try await request.value
        let states = try #require(response.result?.objectValue?["states"])
        #expect(try HAEntityDecoder.fullStates(from: states).map(\.entityID) == ["sensor.used"])
    }

    @Test func queuedLightingAndRunningCommandsRetainTargetsUntilCompletion() async throws {
        let store = HAEntityStore()
        store.replace(with: [HAEntity(entityID: "light.used", state: "off",
            attributes: ["supported_color_modes": .array([.string("brightness")])])])
        let transport = ScopeLightingTransport()
        let lighting = LightingCommandCoordinator(connection: transport, store: store)
        lighting.scheduleBrightness(entityID: "light.used", brightness: 128)
        #expect(store.retainedEntityIDs == ["light.used"])
        lighting.cancelScheduledBrightness(entityID: "light.used")
        #expect(store.retainedEntityIDs.isEmpty)
        lighting.toggle(entityID: "light.used")
        try await eventually { transport.pending != nil }
        #expect(store.retainedEntityIDs == ["light.used"])
        store.apply(.init(changed: ["light.used": HAEntityChange(state: "on")]))
        transport.complete()
        try await eventually { lighting.intentions.isEmpty && store.retainedEntityIDs.isEmpty }
        #expect(lighting.statuses["light.used"] == .confirmed(action: "Allumer"))

        let commands = HACommandClient(connection: transport, store: store)
        commands.scheduleBrightness(entityID: "light.used", brightness: 180)
        #expect(store.retainedEntityIDs == ["light.used"])
        commands.cancelScheduledBrightness(entityID: "light.used")
        #expect(store.retainedEntityIDs.isEmpty)
        let task = Task { await commands.execute(.lightTurnOff(entityID: "light.used")) }
        try await eventually { transport.pending != nil }
        #expect(store.retainedEntityIDs == ["light.used"])
        store.apply(.init(changed: ["light.used": HAEntityChange(state: "off", lastUpdated: Date())]))
        transport.complete()
        _ = await task.value
        #expect(store.retainedEntityIDs.isEmpty)
    }

    private func full(_ id: String, _ state: String, members: [String]? = nil) -> JSONValue {
        scopeFullState(id, state, members: members)
    }
    private func eventually(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw ScopeTestError.timeout
    }
}

private enum ScopeTestError: Error { case timeout }
@MainActor @Observable
private final class ScopeSelection { var ids: Set<String>; init(_ ids: Set<String>) { self.ids = ids } }

@MainActor
private final class ScopeFixture {
    let selection: ScopeSelection
    let client: ScopeCommandClient
    let store: HAEntityStore
    let coordinator: EntitySyncCoordinator
    init(ids: Set<String>, domains: Set<String> = [], support: ScopeCommandClient.Support = .server) {
        let selection = ScopeSelection(ids)
        let store = HAEntityStore()
        self.store = store
        let client = ScopeCommandClient(support: support)
        self.selection = selection; self.client = client
        coordinator = EntitySyncCoordinator(client: client, store: store, catalog: EntityCatalog(), scope: {
            .init(roots: selection.ids.union(store.retainedEntityIDs), domains: domains)
        })
    }
    func start() { coordinator.start() }
    func stop() { coordinator.stop() }
}

@MainActor
private final class ScopeCommandClient: HAEntityCommanding {
    enum Support { case server, local, fallback, denied }
    let support: Support
    var activeSessionID: UUID? = UUID()
    var states: [String: JSONValue] = [:]
    var compactPayloads: [[String: JSONValue]] = []
    var eventSubscriptions = 0
    var snapshotRequests = 0
    var registryRequests = 0
    var holdsRegistry = false
    var pendingRegistry: CheckedContinuation<Void, Never>?
    var maximumCompactStreams = 0
    var holdPreparedLiveFrames = false
    var preparedLiveFrames: [() -> Void] = []
    var afterCompactInitial: ((ScopeCommandClient) -> Void)?
    var holdsCompactAcknowledgement = false
    var pendingCompactAcknowledgement: CheckedContinuation<Void, Never>?
    var beforeSnapshot: ((ScopeCommandClient) -> Void)?
    var afterSnapshot: ((ScopeCommandClient) -> Void)?
    private var nextID = 1
    private var sessions: [AsyncStream<HAWebSocketSessionEvent>.Continuation] = []
    private struct Subscription { let payload: [String: JSONValue]; let compact: Bool; let callback: WebSocketMessageRouter.EventHandler }
    private var handlers: [Int: Subscription] = [:]
    var activeCount: Int { handlers.count }
    init(support: Support) { self.support = support }
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> {
        AsyncStream { continuation in
            sessions.append(continuation)
            if let activeSessionID { continuation.yield(.authenticated(activeSessionID)) }
        }
    }
    func disconnect() {
        if let session = activeSessionID { for continuation in sessions { continuation.yield(.disconnected(session)) } }
        activeSessionID = nil; handlers.removeAll()
    }
    func reconnect() {
        activeSessionID = UUID()
        for continuation in sessions { continuation.yield(.authenticated(activeSessionID!)) }
    }
    func callbacks() -> [WebSocketMessageRouter.EventHandler] { handlers.values.map(\.callback) }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        if type == "config/entity_registry/list_for_display" {
            registryRequests += 1
            if holdsRegistry { await withCheckedContinuation { pendingRegistry = $0 } }
            return response(.object(["entities": .array([])]))
        }
        if type == "get_states" {
            snapshotRequests += 1
            let before = beforeSnapshot; beforeSnapshot = nil; before?(self)
            return response(.array(Array(states.values)))
        }
        throw HARouterError.rejected("Unexpected command")
    }
    func sendFilteredCommand(type: String, payload: [String: JSONValue], timeout: Duration,
                             filter: @escaping WebSocketMessageRouter.ValueFilter) async throws -> HACommandResponse {
        let raw = try await sendCommand(type: type, payload: payload, timeout: timeout)
        let result = raw.result.flatMap(filter)
        let after = afterSnapshot; afterSnapshot = nil; after?(self)
        return HACommandResponse(id: raw.id, success: true, result: result, errorCode: nil, errorMessage: nil)
    }
    func subscribePreparedEntities(type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter, preparation: @escaping WebSocketMessageRouter.EventPreparation,
        eventHandler: @escaping WebSocketMessageRouter.EntityEventHandler) async throws -> HACommandResponse {
        let gate = HACompactInitialGate()
        return try await subscribeFiltered(type: type, payload: payload, timeout: timeout, filter: filter) { [weak self] value in
            guard let initial = gate.take() else { return }
            let prepared = preparation(value, initial)
            if !initial, self?.holdPreparedLiveFrames == true {
                self?.preparedLiveFrames.append { eventHandler(prepared) }
            } else { eventHandler(prepared) }
        }
    }
    func sendPreparedEntitySnapshot(payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter, preparation: @escaping WebSocketMessageRouter.SnapshotPreparation,
        onSnapshot: @escaping WebSocketMessageRouter.SnapshotHandler) async throws -> HACommandResponse {
        let raw = try await sendCommand(type: "get_states", payload: payload, timeout: timeout)
        guard let value = raw.result.flatMap(filter) else { throw HAEntityDecodingError.invalidPayload }
        onSnapshot(try preparation(value))
        let after = afterSnapshot; afterSnapshot = nil; after?(self)
        return HACommandResponse(id: raw.id, success: true, result: nil, errorCode: nil, errorMessage: nil)
    }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
                   eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        let compact = type == "subscribe_entities"
        if compact {
            compactPayloads.append(payload)
            if support == .denied { throw HARouterError.rejected("Unauthorized") }
            if support == .fallback { throw HARouterError.rejected("unknown command") }
            if support == .local, payload["include"] != nil { throw HARouterError.rejected("extra keys not allowed: include") }
        } else { eventSubscriptions += 1 }
        let id = nextID; nextID += 1
        handlers[id] = .init(payload: payload, compact: compact, callback: eventHandler)
        maximumCompactStreams = max(maximumCompactStreams, handlers.values.filter(\.compact).count)
        if compact {
            let selected = states.filter { includes($0.key, payload: payload) }.mapValues { value in
                JSONValue.object(["s": value.objectValue?["state"] ?? .null, "a": value.objectValue?["attributes"] ?? .object([:])])
            }
            eventHandler(.object(["a": .object(selected)]))
            let after = afterCompactInitial; afterCompactInitial = nil; after?(self)
        }
        if compact && holdsCompactAcknowledgement {
            await withCheckedContinuation { pendingCompactAcknowledgement = $0 }
        }
        return HACommandResponse(id: id, success: true, result: .null, errorCode: nil, errorMessage: nil)
    }
    func unsubscribe(subscriptionID: Int, timeout: Duration) async throws { handlers.removeValue(forKey: subscriptionID) }
    func emit(id: String, state: String, members: [String]? = nil) {
        let full = scopeFullState(id, state, members: members)
        states[id] = full
        for subscription in Array(handlers.values) {
            guard !subscription.compact || includes(id, payload: subscription.payload) else { continue }
            if subscription.compact {
                subscription.callback(.object(["a": .object([id: .object(["s": .string(state), "a": full.objectValue?["attributes"] ?? .object([:])])])]))
            } else { subscription.callback(.object(["data": .object(["entity_id": .string(id), "new_state": full])])) }
        }
    }
    private func includes(_ id: String, payload: [String: JSONValue]) -> Bool {
        guard let include = payload["include"]?.objectValue else { return true }
        let domain = String(id.prefix(while: { $0 != "." }))
        return include["entities"]?.arrayValue?.contains(.string(id)) == true || include["domains"]?.arrayValue?.contains(.string(domain)) == true
    }
    private func response(_ value: JSONValue) -> HACommandResponse { .init(id: 0, success: true, result: value, errorCode: nil, errorMessage: nil) }
}

private func scopeFullState(_ id: String, _ state: String, members: [String]? = nil) -> JSONValue {
    .object(["entity_id": .string(id), "state": .string(state), "attributes": .object(
        members.map { ["entity_id": .array($0.map(JSONValue.string))] } ?? [:]
    )])
}

private final class ScopeWireTransport: WebSocketTransport, Sendable {
    private let commands = Mutex<[String: Int]>([:])
    func id(for type: String) -> Int? { commands.withLock { $0[type] } }
    func connect(to url: URL) async throws {}
    func send(text: String) async throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        if let object = value.objectValue, let type = object["type"]?.stringValue, let id = object["id"]?.intValue {
            commands.withLock { $0[type] = id }
        }
    }
    func receive() async throws -> String { throw CancellationError() }
    func disconnect() async {}
}

private func scopeWireText(_ value: JSONValue) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }
private func scopeWireResult(_ id: Int) -> String {
    scopeWireText(.object(["id": .number(Double(id)), "type": .string("result"), "success": .bool(true), "result": .null]))
}
private func scopeWireEvent(_ id: Int, _ value: JSONValue) -> String {
    scopeWireText(.object(["id": .number(Double(id)), "type": .string("event"), "event": value]))
}

@MainActor
private final class ScopeLightingTransport: HAEntityCommanding {
    let activeSessionID: UUID? = UUID()
    var pending: CheckedContinuation<HACommandResponse, Error>?
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> { AsyncStream { _ in } }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        try await withCheckedThrowingContinuation { pending = $0 }
    }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
                   eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        .init(id: 1, success: true, result: .null, errorCode: nil, errorMessage: nil)
    }
    func complete() {
        let continuation = pending; pending = nil
        continuation?.resume(returning: .init(id: 1, success: true, result: .object(["context": .object(["id": .string("test")])]), errorCode: nil, errorMessage: nil))
    }
}
