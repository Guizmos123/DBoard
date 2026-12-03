import Foundation
import Synchronization

/// Explicit roots plus the two domains whose complete discovery is an existing feature.
nonisolated struct HAOperationalEntityScope: Equatable, Sendable {
    var roots: Set<String>
    var domains: Set<String> = ["update", "calendar"]

    func contains(_ id: String) -> Bool {
        roots.contains(id) || domains.contains(String(id.prefix(while: { $0 != "." })))
    }

    static func isValidEntityID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
            && id.utf8.allSatisfy { $0 == 46 || $0 == 95 || (48...57).contains($0) || (97...122).contains($0) }
    }

    @MainActor static func configured(
        preferences: HomeOverviewPreferences, pages: [DashboardPage], retainedIDs: Set<String> = []
    ) -> Self {
        var ids = fixedSources.union(retainedIDs)
        ids.formUnion([
            preferences.lightsGroupID, preferences.doorsGroupID, preferences.windowsGroupID,
            preferences.alarmEntityID, preferences.mediaPlayerEntityID, preferences.artworkMediaPlayerEntityID,
            preferences.weatherEntityID, preferences.outdoorTemperatureEntityID, preferences.indoorTemperatureEntityID,
            preferences.humidityEntityID, preferences.currentPowerEntityID, preferences.todayEnergyEntityID
        ])
        let outlets = preferences.configuredOutletIDs
        ids.formUnion(outlets)
        ids.formUnion(outlets.compactMap(preferences.outletPowerSensorID(for:)))
        ids.formUnion(preferences.includedLightIDs + preferences.excludedLightIDs
            + preferences.includedDoorIDs + preferences.includedWindowIDs + preferences.additionalOpeningIDs)
        for association in preferences.cameraAssociations {
            ids.formUnion([association.cameraEntityID, association.motionEntityID])
        }
        // SavedDashboardCardView currently consumes only the first associated entity.
        for page in pages {
            for section in page.sections {
                for card in section.cards { if let id = card.entityIDs.first { ids.insert(id) } }
            }
        }
        if preferences.weatherEntityID == "weather.ozan" {
            ids.insert("sun.sun")
            ids.formUnion(["temperature", "humidity", "uv", "cloud_cover", "daily_precipitation",
                           "rain_chance", "snow_chance", "freeze_chance", "next_rain"].map { "sensor.ozan_" + $0 })
        }
        ids.remove("")
        return Self(roots: ids)
    }

    // Installed fixed pages, their detail sheets, fixed security badges and mailbox.
    // Keep this inventory explicit: no broad sensor/light/binary_sensor domain subscription.
    static let fixedSources: Set<String> = [
        "alarm_control_panel.alarmo",
        "cover.portail",
        "cover.porte_garage",
        "group.fenetre",
        "group.porte",
        "input_boolean.bal",
        "light.lampe_canape",
        "light.lumiere_abris",
        "light.lumiere_buanderie",
        "light.lumiere_chambre_louis",
        "light.lumiere_chambre_parentale",
        "light.lumiere_chambre_samuel",
        "light.lumiere_couloir",
        "light.lumiere_cuisine",
        "light.lumiere_dressing",
        "light.lumiere_ext_cote",
        "light.lumiere_ext_garage",
        "light.lumiere_ext_terrasse",
        "light.lumiere_garage",
        "light.lumiere_salle_de_bain",
        "light.lumiere_wc",
        "light.ruban_led",
        "light.ruban_louis",
        "light.ruban_samuel",
        "light.ruban_tv",
        "sensor.01_weather_alert",
        "sensor.bal_last_changed",
        "sensor.batterie_fenetre_buanderie",
        "sensor.batterie_fenetre_chambre_louis",
        "sensor.batterie_fenetre_chambre_parentale",
        "sensor.batterie_fenetre_chambre_samuel",
        "sensor.batterie_fenetre_cuisine",
        "sensor.batterie_fenetre_garage",
        "sensor.batterie_fenetre_sdb",
        "sensor.batterie_portail",
        "sensor.batterie_porte_abris",
        "sensor.batterie_porte_baie",
        "sensor.batterie_porte_baie_droite",
        "sensor.batterie_porte_baie_gauche",
        "sensor.batterie_porte_bal",
        "sensor.batterie_porte_cuisine",
        "sensor.batterie_porte_entree",
        "sensor.batterie_porte_garage",
        "sensor.humidite_buanderie",
        "sensor.humidite_chambre_parentale",
        "sensor.humidite_louis",
        "sensor.humidite_salon",
        "sensor.humidite_samuel",
        "sensor.humidite_sdb",
        "sensor.inverter_704000328490_power_ch_1",
        "sensor.inverter_704000328490_power_ch_2",
        "sensor.inverter_704000328490_temperature",
        "sensor.inverter_705000042532_power_ch_1",
        "sensor.inverter_705000042532_power_ch_2",
        "sensor.inverter_705000042532_temperature",
        "sensor.megane_autonomie_de_la_batterie",
        "sensor.megane_batterie",
        "sensor.megane_charging_mode",
        "sensor.megane_etat_de_charge",
        "sensor.megane_etat_du_branchement",
        "sensor.megane_kilometrage",
        "sensor.megane_km_jour",
        "sensor.megane_temperature_exterieure",
        "sensor.megane_temps_de_charge_restant",
        "sensor.temperature_buanderie",
        "sensor.temperature_chambre_parentale",
        "sensor.temperature_louis",
        "sensor.temperature_salon",
        "sensor.temperature_samuel",
        "sensor.temperature_sdb",
        "switch.lampe_chevet",
        "switch.lampe_guirlande",
        "switch.lampe_led",
        "switch.lumiere_salle_a_manger",
        "switch.lumiere_salon",
    ]
}

nonisolated struct HAEntityFilterDiagnostics: Equatable, Sendable {
    var received = 0
    var ignored = 0
    var decoded = 0
    var applied = 0
    var operationalEntities = 0
}

/// Runs on the WebSocket router, before HAEntityDecoder and before its MainActor handler.
/// Only membership IDs are cached, never states of entities outside the scope.
nonisolated final class HAOperationalEntityFilter: Sendable {
    private struct State: Sendable {
        var scope: HAOperationalEntityScope?
        var members: [String: Set<String>] = [:]
        var sequence = 0
        var enabled = false
        var operationalCount = 0
        var diagnostics = HAEntityFilterDiagnostics()
        var resolved: HAOperationalEntityScope?
        var payload: [String: JSONValue] = [:]
        var selectionRevision = 0

        mutating func refreshSelection() {
            let next = scope.map { HAOperationalEntityScope(roots: required, domains: $0.domains) }
            guard selectionRevision == 0 || next != resolved else { return }
            resolved = next
            selectionRevision &+= 1
            if let next {
                payload = ["include": .object([
                    "entities": .array(next.roots.filter(HAOperationalEntityScope.isValidEntityID).sorted().map(JSONValue.string)),
                    "domains": .array(next.domains.sorted().map(JSONValue.string))
                ])]
            } else { payload = [:] }
        }

        var required: Set<String> {
            guard let scope else { return [] }
            var result = scope.roots
            var pending = Array(result)
            while let id = pending.popLast() {
                for member in members[id] ?? [] where result.insert(member).inserted { pending.append(member) }
            }
            return result
        }
        func includes(_ id: String, required: Set<String>) -> Bool {
            guard let scope else { return true }
            return required.contains(id) || scope.domains.contains(String(id.prefix(while: { $0 != "." })))
        }
        mutating func memberships(added: [String: JSONValue], changed: [String: JSONValue], removed: [String]) -> Bool {
            let mayChange = added.contains { members[$0.key]?.isEmpty == false || $0.value.objectValue?["a"]?.objectValue?["entity_id"] != nil }
                || changed.contains {
                    $0.value.objectValue?["+"]?.objectValue?["a"]?.objectValue?["entity_id"] != nil
                        || $0.value.objectValue?["-"]?.objectValue?["a"]?.arrayValue?.contains(.string("entity_id")) == true
                }
                || removed.contains { members[$0]?.isEmpty == false }
            guard mayChange else { return false }
            var visited = Set<String>()
            let pending = Array(added.keys) + Array(changed.keys)
            // Revisit newly discovered children in this same snapshot, irrespective of dictionary order.
            while true {
                let required = required
                var progressed = false
                for id in pending where !visited.contains(id) && includes(id, required: required) {
                    visited.insert(id); progressed = true
                    if let value = added[id]?.objectValue {
                        members[id] = Set(value["a"]?.objectValue?["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                    } else if let patch = changed[id]?.objectValue {
                        if let value = patch["+"]?.objectValue?["a"]?.objectValue?["entity_id"] {
                            members[id] = Set(value.arrayValue?.compactMap(\.stringValue) ?? [])
                        }
                        if patch["-"]?.objectValue?["a"]?.arrayValue?.contains(.string("entity_id")) == true { members[id] = [] }
                    }
                }
                if !progressed { break }
            }
            for id in removed { members.removeValue(forKey: id) }
            let wanted = required
            members = members.filter { includes($0.key, required: wanted) }
            return true
        }
    }
    private let state: Mutex<State>

    init(scope: HAOperationalEntityScope?) {
        var initial = State(scope: scope)
        initial.refreshSelection()
        state = Mutex(initial)
    }
    var selectionRevision: Int { state.withLock { $0.selectionRevision } }
    var requiredIDs: Set<String> { state.withLock { $0.resolved?.roots ?? [] } }
    var scope: HAOperationalEntityScope? { state.withLock { $0.scope } }
    var resolvedScope: HAOperationalEntityScope? {
        state.withLock { $0.resolved }
    }
    func configure(_ scope: HAOperationalEntityScope?) {
        state.withLock { state in
            guard state.scope != scope else { return }
            state.scope = scope
            let wanted = state.required
            state.members = state.members.filter { state.includes($0.key, required: wanted) }
            state.refreshSelection()
        }
    }
    func resetMemberships() {
        state.withLock { $0.members.removeAll(); $0.refreshSelection() }
    }
    func includes(_ id: String) -> Bool { state.withLock { $0.resolved?.contains(id) ?? true } }
    func setDiagnosticsEnabled(_ enabled: Bool) {
        state.withLock {
            $0.enabled = enabled
            $0.diagnostics = .init(operationalEntities: enabled ? $0.operationalCount : 0)
        }
    }
    var diagnostics: HAEntityFilterDiagnostics { state.withLock { $0.diagnostics } }
    func recordDecoded() { state.withLock { if $0.enabled { $0.diagnostics.decoded += 1 } } }
    func recordApplied(count: Int) {
        state.withLock {
            $0.operationalCount = count
            if $0.enabled { $0.diagnostics.applied += 1; $0.diagnostics.operationalEntities = count }
        }
    }
    func recordOperationalCount(_ count: Int) {
        state.withLock {
            $0.operationalCount = count
            if $0.enabled { $0.diagnostics.operationalEntities = count }
        }
    }

    var serverPayload: [String: JSONValue] { state.withLock { $0.payload } }

    func compact(_ value: JSONValue, initial: Bool) -> JSONValue? {
        state.withLock { state in
            if state.enabled { state.diagnostics.received += 1 }
            guard let event = value.objectValue else { return nil }
            if state.scope == nil { return value }
            let added = event["a"]?.objectValue ?? [:]
            let changed = event["c"]?.objectValue ?? [:]
            let removed = event["r"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let previousRequired = state.resolved?.roots ?? []
            if !initial,
               !added.keys.contains(where: { state.includes($0, required: previousRequired) }),
               !changed.keys.contains(where: { state.includes($0, required: previousRequired) }),
               !removed.contains(where: { state.includes($0, required: previousRequired) }) {
                if state.enabled { state.diagnostics.ignored += 1 }
                return nil
            }
            if state.memberships(added: added, changed: changed, removed: removed) { state.refreshSelection() }
            let required = state.resolved?.roots ?? []
            let a = added.filter { state.includes($0.key, required: required) }
            let c = changed.filter { state.includes($0.key, required: required) }
            let r = removed.filter { state.includes($0, required: required) }
            guard initial || !a.isEmpty || !c.isEmpty || !r.isEmpty else {
                if state.enabled { state.diagnostics.ignored += 1 }; return nil
            }
            return .object(["a": .object(a), "c": .object(c), "r": .array(r.map(JSONValue.string))])
        }
    }

    func stateChanged(_ value: JSONValue) -> JSONValue? {
        state.withLock { state in
            state.sequence += 1
            if state.enabled { state.diagnostics.received += 1 }
            guard var event = value.objectValue, let data = event["data"]?.objectValue,
                  let id = data["entity_id"]?.stringValue else { return nil }
            guard state.resolved?.contains(id) ?? true else {
                if state.enabled { state.diagnostics.ignored += 1 }; return nil
            }
            if let attributes = data["new_state"]?.objectValue?["attributes"]?.objectValue {
                let members = Set(attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                if (state.members[id] ?? []) != members { state.members[id] = members; state.refreshSelection() }
            } else if data["new_state"] == .null, state.members.removeValue(forKey: id) != nil { state.refreshSelection() }
            event["_dboard_sequence"] = .number(Double(state.sequence))
            return .object(event)
        }
    }

    /// Temporary raw lookup only. Unused attributes are never decoded into HAEntity.
    /// The fence marks wire order; the router commits the prepared snapshot before
    /// forwarding later deltas, without buffering live transitions on MainActor.
    func snapshot(_ value: JSONValue) -> JSONValue? {
        state.withLock { state in
            guard let states = value.arrayValue else { return nil }
            if state.scope == nil {
                state.sequence += 1
                return .object(["states": value, "fence": .number(Double(state.sequence))])
            }
            let indexed = Dictionary(states.compactMap { item -> (String, JSONValue)? in
                guard let id = item.objectValue?["entity_id"]?.stringValue else { return nil }
                return (id, item)
            }, uniquingKeysWith: { _, last in last })
            // Inspect attributes only for roots, used domains and their descendants.
            // Missing groups must clear old-session/old-snapshot membership too.
            var pending = Array(state.scope?.roots ?? Set(indexed.keys))
            if let scope = state.scope {
                pending += indexed.keys.filter { scope.domains.contains(String($0.prefix(while: { $0 != "." }))) }
            }
            var visited = Set<String>()
            while let id = pending.popLast() {
                guard visited.insert(id).inserted else { continue }
                let members = Set(indexed[id]?.objectValue?["attributes"]?.objectValue?["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? [])
                state.members[id] = members
                pending.append(contentsOf: members)
            }
            state.members = state.members.filter { visited.contains($0.key) }
            state.refreshSelection()
            let required = state.resolved?.roots ?? []
            let selected = states.filter { item in
                guard let id = item.objectValue?["entity_id"]?.stringValue else { return false }
                return state.includes(id, required: required)
            }
            state.sequence += 1
            return .object(["states": .array(selected), "fence": .number(Double(state.sequence))])
        }
    }
}

/// Each subscription must deliver its initial snapshot even when the selection is empty.
nonisolated final class HACompactInitialGate: Sendable {
    private struct State: Sendable { var first = true; var active = true }
    private let state = Mutex(State())
    func take() -> Bool? {
        state.withLock {
            guard $0.active else { return nil }
            let first = $0.first; $0.first = false; return first
        }
    }
    func close() { state.withLock { $0.active = false } }
}
