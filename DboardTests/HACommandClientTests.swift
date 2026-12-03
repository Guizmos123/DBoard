import Foundation
import Synchronization
import Testing
@testable import Dboard

@MainActor
struct HACommandClientTests {
    @Test func switchCommandsDoNotRequireOutletDeviceClass() async {
        let variants: [[String: JSONValue]] = [[:], ["device_class": .string("outlet")]]
        for attributes in variants {
            let id = "switch.configured_plug"
            let (client, transport, store) = makeClient(entity: HAEntity(entityID: id, state: "off", attributes: attributes))
            transport.onSend = { store.apply(.init(changed: [id: HAEntityChange(state: "on")])) }
            _ = await client.execute(.switchTurnOn(entityID: id))
            #expect(transport.payloads.count == 1)
            #expect(transport.payloads.first?["domain"] == .string("switch"))
            #expect(transport.payloads.first?["service"] == .string("turn_on"))
            transport.onSend = { store.apply(.init(changed: [id: HAEntityChange(state: "off")])) }
            _ = await client.execute(.switchTurnOff(entityID: id))
            #expect(transport.payloads.count == 2)
            #expect(transport.payloads.last?["service"] == .string("turn_off"))
        }
    }

    @Test func encodesCallServiceAndSupportedLightParameters() async throws {
        let (client, transport, _) = makeClient(entity: light())
        let result = await client.execute(.lightTurnOn(
            entityID: "light.desk",
            parameters: .init(
                brightness: 128, colorTemperatureKelvin: 3_000,
                color: HARGBColor(red: 1, green: 2, blue: 3)
            )
        ))
        let payload = try #require(transport.payloads.first)
        #expect(payload["domain"] == .string("light"))
        #expect(payload["service"] == .string("turn_on"))
        let data = try #require(payload["service_data"]?.objectValue)
        #expect(data["entity_id"] == .string("light.desk"))
        #expect(data["brightness"] == .number(128))
        #expect(data["color_temp_kelvin"] == .number(3_000))
        #expect(data["rgb_color"] == .array([.number(1), .number(2), .number(3)]))
        if case .uncertain = result {} else { Issue.record("Sans nouvel état, le résultat doit rester non confirmé") }
    }

    @Test func rejectsUnsupportedCapabilitiesInvalidParametersAndSensitiveDomains() async {
        let basic = HAEntity(
            entityID: "light.basic", state: "off",
            attributes: ["supported_color_modes": .array([.string("on_off")])]
        )
        let (client, transport, _) = makeClient(entity: basic)
        let unsupported = await client.execute(.lightTurnOn(
            entityID: "light.basic", parameters: .init(brightness: 100)
        ))
        if case .failed = unsupported {} else { Issue.record("Capacité non supportée acceptée") }
        #expect(transport.payloads.isEmpty)

        let ranged = light()
        let (rangeClient, rangeTransport, _) = makeClient(entity: ranged)
        _ = await rangeClient.execute(.lightTurnOn(
            entityID: "light.desk", parameters: .init(colorTemperatureKelvin: 9_000)
        ))
        #expect(rangeTransport.payloads.isEmpty)

        let garage = HAEntity(entityID: "cover.garage", state: "closed", attributes: [:])
        let (safeClient, safeTransport, _) = makeClient(entity: garage)
        _ = await safeClient.execute(.switchTurnOn(entityID: "cover.garage"))
        #expect(safeTransport.payloads.isEmpty)
    }

    @Test func distinguishesAcceptanceFromObservableConfirmation() async {
        let entity = light()
        let (client, transport, store) = makeClient(entity: entity)
        transport.onSend = {
            store.apply(HAEntityDelta(changed: ["light.desk": HAEntityChange(
                state: "on", lastUpdated: Date(timeIntervalSince1970: 2)
            )]))
        }
        let result = await client.execute(.lightTurnOn(entityID: "light.desk"))
        #expect(result == .confirmed(action: "Allumer"))

        let scene = HAEntity(entityID: "scene.evening", state: "scening", attributes: [:])
        let (sceneClient, _, _) = makeClient(entity: scene)
        let accepted = await sceneClient.execute(.sceneTurnOn(entityID: "scene.evening"))
        #expect(accepted == .accepted(action: "Déclencher la scène"))
    }

    @Test func stateAlreadyConformDoesNotCreateFalseConfirmation() async {
        var entity = light(); entity.state = "on"
        let (client, _, _) = makeClient(entity: entity)
        let result = await client.execute(.lightTurnOn(entityID: "light.desk"))
        if case .uncertain = result {} else { Issue.record("Un ancien état conforme a confirmé la commande") }
    }

    @Test func explicitRejectionAndDisconnectAreNotRetransmitted() async {
        let (client, transport, _) = makeClient(entity: light())
        transport.error = HARouterError.rejected("Unauthorized")
        let rejected = await client.execute(.lightTurnOff(entityID: "light.desk"))
        if case .failed = rejected {} else { Issue.record("Le refus devrait être définitif") }
        #expect(transport.payloads.count == 1)

        transport.error = HARouterError.disconnected
        let uncertain = await client.execute(.lightTurnOff(entityID: "light.desk"))
        if case .uncertain = uncertain {} else { Issue.record("La déconnexion devrait être incertaine") }
        #expect(transport.payloads.count == 2)

        transport.error = HARouterError.timeout
        _ = await client.execute(.lightTurnOff(entityID: "light.desk"))
        #expect(transport.payloads.count == 3)
    }

    @Test func refusesMissingSessionAndUnavailableEntityBeforeSending() async {
        let unavailable = HAEntity(entityID: "switch.plug", state: "unavailable", attributes: [:])
        let (client, transport, _) = makeClient(entity: unavailable)
        _ = await client.execute(.switchTurnOn(entityID: "switch.plug"))
        #expect(transport.payloads.isEmpty)
        transport.activeSessionID = nil
        let store = HAEntityStore(); store.replace(with: [light()])
        let disconnected = HACommandClient(connection: transport, store: store, clock: ImmediateCommandClock())
        _ = await disconnected.execute(.lightTurnOff(entityID: "light.desk"))
        #expect(transport.payloads.isEmpty)
    }

    @Test func brightnessDebounceKeepsOnlyFinalValue() async throws {
        let clock = ControlledCommandClock()
        let (client, transport, _) = makeClient(entity: light(), clock: clock)
        client.scheduleBrightness(entityID: "light.desk", brightness: 10)
        client.scheduleBrightness(entityID: "light.desk", brightness: 20)
        client.scheduleBrightness(entityID: "light.desk", brightness: 30)
        for _ in 0..<100 {
            if await clock.pendingCount > 0 { break }
            await Task.yield()
        }
        await clock.releaseAll()
        for _ in 0..<50 where transport.payloads.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(transport.payloads.count == 1)
        #expect(transport.payloads.first?["service_data"]?.objectValue?["brightness"] == .number(30))
    }

    @Test func serializesOneEntityWhileOtherEntitiesRemainIndependent() async throws {
        let store = HAEntityStore()
        store.replace(with: [light(), HAEntity(entityID: "switch.plug", state: "off", attributes: [:])])
        let transport = CommandTransportStub()
        let gate = CommandSendGate()
        transport.beforeReturn = { await gate.wait() }
        let client = HACommandClient(
            connection: transport, store: store, clock: ImmediateCommandClock(),
            responseTimeout: .seconds(1), confirmationTimeout: .milliseconds(1)
        )
        let first = Task { await client.execute(.lightTurnOff(entityID: "light.desk")) }
        await waitUntil { transport.payloads.count == 1 }
        let duplicate = await client.execute(.lightTurnOn(entityID: "light.desk"))
        if case .failed = duplicate {} else { Issue.record("Le double envoi n’a pas été bloqué") }
        let independent = Task { await client.execute(.switchTurnOn(entityID: "switch.plug")) }
        await waitUntil { transport.payloads.count == 2 }
        await gate.releaseAll()
        _ = await first.value
        _ = await independent.value
        #expect(transport.payloads.count == 2)
    }

    @Test func sessionChangeCannotConfirmAnOldCommand() async {
        let (client, transport, store) = makeClient(entity: light())
        transport.onSend = {
            transport.activeSessionID = UUID()
            store.apply(HAEntityDelta(changed: ["light.desk": HAEntityChange(state: "on")]))
        }
        let result = await client.execute(.lightTurnOn(entityID: "light.desk"))
        if case .uncertain = result {} else { Issue.record("Une autre session a confirmé la commande") }
    }

    @Test func updateInstallAndPersistentDismissUseExplicitSafePayloads() async throws {
        let update = HAEntity(
            entityID: "update.core", state: "on",
            attributes: ["supported_features": .number(8), "latest_version": .string("2")]
        )
        let (client, transport, _) = makeClient(entity: update)
        let accepted = await client.execute(.updateInstall(entityID: "update.core", backup: true))
        #expect(accepted == .accepted(action: "Installer la mise à jour"))
        let updatePayload = try #require(transport.payloads.first)
        #expect(updatePayload["domain"] == .string("update"))
        #expect(updatePayload["service"] == .string("install"))
        #expect(updatePayload["service_data"]?.objectValue?["backup"] == .bool(true))

        let dismissed = await client.execute(.dismissPersistentNotification(notificationID: "door"))
        #expect(dismissed == .accepted(action: "Acquitter la notification"))
        let dismissPayload = try #require(transport.payloads.last)
        #expect(dismissPayload["domain"] == .string("persistent_notification"))
        #expect(dismissPayload["service"] == .string("dismiss"))
        #expect(dismissPayload["service_data"]?.objectValue?["notification_id"] == .string("door"))
    }

    @Test(arguments: [true, false])
    func skippingAnUpdateRequiresTheExpectedSkippedVersion(confirmed: Bool) async throws {
        let id = "update.core"
        let entity = HAEntity(entityID: id, state: "on", attributes: ["latest_version": .string("2")])
        let (client, transport, store) = makeClient(entity: entity)
        transport.onSend = {
            store.apply(.init(changed: [id: .init(state: "off", attributes: [
                "skipped_version": .string(confirmed ? "2" : "1")
            ])]))
        }

        let result = await client.execute(.updateSkip(entityID: id, version: "2"))
        let payload = try #require(transport.payloads.first)
        #expect(payload["domain"] == .string("update"))
        #expect(payload["service"] == .string("skip"))
        #expect(payload["service_data"] == .object(["entity_id": .string(id)]))
        switch result {
        case .confirmed: #expect(confirmed)
        case .uncertain: #expect(!confirmed)
        default: Issue.record("Résultat inattendu : \(result)")
        }
    }

    @Test func cannotSkipAnAutomaticallyUpdatedEntityOrADifferentVersion() async {
        let id = "update.core"
        for autoUpdate in [true, false] {
            let entity = HAEntity(entityID: id, state: "on", attributes: [
                "latest_version": .string("2"), "auto_update": .bool(autoUpdate)
            ])
            let (client, transport, _) = makeClient(entity: entity)
            let result = await client.execute(.updateSkip(entityID: id, version: autoUpdate ? "2" : "1"))
            #expect(transport.payloads.isEmpty)
            if case .failed = result {} else { Issue.record("Une version non éligible a été acceptée") }
        }
    }

    @Test func mediaPresentationExpandsOnlyForPlayingOrPausedControlPlayer() {
        let id = "media_player.control"
        for state in ["playing", "paused", "idle", "off", "standby", "unknown", "unavailable", "buffering"] {
            let entity = HAEntity(entityID: id, state: state, attributes: [:])
            #expect(HAAppleTVSnapshot(entity: entity, selectedEntityID: id).opensExpanded == ["playing", "paused"].contains(state))
            #expect(!HAAppleTVSnapshot(entity: entity, selectedEntityID: "media_player.artwork").opensExpanded)
        }
    }

    @Test func updateBackupIsOmittedOrRejectedAccordingToCapabilities() async {
        let update = HAEntity(entityID: "update.core", state: "on", attributes: ["supported_features": .number(0)])
        let (client, transport, _) = makeClient(entity: update)
        _ = await client.execute(.updateInstall(entityID: "update.core", backup: nil))
        #expect(transport.payloads.first?["service_data"]?.objectValue?["backup"] == nil)
        _ = await client.execute(.updateInstall(entityID: "update.core", backup: true))
        #expect(transport.payloads.count == 1)
    }

    @Test func alarmCommandsUseOfficialServicesRequireCapabilitiesInUIAndConfirmState() async throws {
        let alarm = HAEntity(entityID: "alarm_control_panel.standard", state: "disarmed", attributes: ["supported_features": .number(5), "code_arm_required": .bool(false)])
        let (client, transport, store) = makeClient(entity: alarm)
        transport.onSend = { store.apply(HAEntityDelta(changed: ["alarm_control_panel.standard": HAEntityChange(state: "armed_home")])) }
        let result = await client.execute(.alarmArmHome(entityID: alarm.entityID))
        #expect(result == .confirmed(action: "Activer le mode Présence"))
        #expect(transport.payloads.first?["domain"] == .string("alarm_control_panel"))
        #expect(transport.payloads.first?["service"] == .string("alarm_arm_home"))

        let coded = HAEntity(entityID: alarm.entityID, state: "disarmed", attributes: ["code_format": .string("number")])
        let (codedClient, codedTransport, _) = makeClient(entity: coded)
        _ = await codedClient.execute(.alarmArmNight(entityID: coded.entityID))
        #expect(codedTransport.payloads.isEmpty)
    }

    @Test func appleTVPowerUsesDeclaredFeaturesAndConfirmsActivePlayback() async {
        let id = HAAppleTVSnapshot.entityID
        let entity = HAEntity(entityID: id, state: "off", attributes: ["supported_features": .number(384)])
        let (client, transport, store) = makeClient(entity: entity)
        transport.onSend = {
            let state = transport.payloads.last?["service"] == .string("turn_on") ? "playing" : "standby"
            store.apply(.init(changed: [id: HAEntityChange(state: state)]))
        }
        let on = await client.execute(.mediaPlayerPower(entityID: id, on: true))
        let off = await client.execute(.mediaPlayerPower(entityID: id, on: false))
        #expect(on == .confirmed(action: "Allumer Apple TV"))
        #expect(off == .confirmed(action: "Éteindre Apple TV"))
        #expect(transport.payloads.map { $0["domain"] } == [.string("media_player"), .string("media_player")])
        #expect(transport.payloads.map { $0["service"] } == [.string("turn_on"), .string("turn_off")])
        #expect(transport.payloads.first?["service_data"]?.objectValue?["entity_id"] == .string(id))
    }

    @Test func appleTVRapidPowerRequestsDoNotSendConcurrentCommands() async {
        let id = HAAppleTVSnapshot.entityID
        let (client, transport, store) = makeClient(entity: HAEntity(entityID: id, state: "off", attributes: ["supported_features": .number(384)]))
        let gate = CommandSendGate()
        transport.beforeReturn = { await gate.wait() }
        transport.onSend = { store.apply(.init(changed: [id: HAEntityChange(state: "playing")])) }
        let first = Task { await client.execute(.mediaPlayerPower(entityID: id, on: true)) }
        for _ in 0..<1000 { if !transport.payloads.isEmpty { break }; await Task.yield() }
        let duplicate = await client.execute(.mediaPlayerPower(entityID: id, on: false))
        #expect(duplicate == .failed(action: "Éteindre Apple TV", message: HACommandError.alreadyInProgress.localizedDescription))
        #expect(transport.payloads.count == 1)
        await gate.releaseAll()
        #expect(await first.value == .confirmed(action: "Allumer Apple TV"))
    }

    @Test func appleTVTransportUsesOnlySupportedServicesAndSeekPayload() async {
        let id = HAAppleTVSnapshot.entityID
        let entity = HAEntity(entityID: id, state: "paused", attributes: ["supported_features": .number(16384 + 1 + 2 + 16 + 32), "media_duration": .number(120), "media_position": .number(30)])
        let (client, transport, store) = makeClient(entity: entity)
        transport.onSend = {
            if transport.payloads.last?["service"] == .string("media_play") { store.apply(.init(changed: [id: HAEntityChange(state: "playing")])) }
            if transport.payloads.last?["service"] == .string("media_pause") { store.apply(.init(changed: [id: HAEntityChange(state: "paused")])) }
        }
        #expect(await client.execute(.mediaPlayerTransport(entityID: id, action: .play)) == .confirmed(action: "Lire"))
        #expect(await client.execute(.mediaPlayerTransport(entityID: id, action: .pause)) == .confirmed(action: "Mettre en pause"))
        _ = await client.execute(.mediaPlayerTransport(entityID: id, action: .previous))
        _ = await client.execute(.mediaPlayerTransport(entityID: id, action: .next))
        _ = await client.execute(.mediaPlayerTransport(entityID: id, action: .seek(65)))
        #expect(transport.payloads.map { $0["service"] } == ["media_play", "media_pause", "media_previous_track", "media_next_track", "media_seek"].map(JSONValue.string))
        #expect(transport.payloads.last?["service_data"]?.objectValue?["seek_position"] == .number(65))
        _ = await client.execute(.mediaPlayerTransport(entityID: id, action: .seek(121)))
        #expect(transport.payloads.count == 5)
        store.apply(.init(changed: [id: HAEntityChange(state: "unavailable")]))
        _ = await client.execute(.mediaPlayerTransport(entityID: id, action: .play))
        #expect(transport.payloads.count == 5)
    }

    @Test func appleTVPowerRejectsMissingCapabilitiesUnavailableAndWrongTargets() async {
        for (id, state, features) in [(HAAppleTVSnapshot.entityID, "off", 0), (HAAppleTVSnapshot.entityID, "unavailable", 384), (HAAppleTVSnapshot.entityID, "unknown", 384)] {
            let (client, transport, _) = makeClient(entity: HAEntity(entityID: id, state: state, attributes: ["supported_features": .number(Double(features))]))
            _ = await client.execute(.mediaPlayerPower(entityID: id, on: true))
            #expect(transport.payloads.isEmpty)
        }
    }

    @Test func configuredMediaPlayerTargetIsNotRestrictedToTheDefaultAppleTV() async {
        let id = "media_player.configured"
        let (client, transport, store) = makeClient(entity: HAEntity(entityID: id, state: "off",
            attributes: ["supported_features": .number(384)]))
        transport.onSend = { store.apply(.init(changed: [id: HAEntityChange(state: "playing")])) }
        let result = await client.execute(.mediaPlayerPower(entityID: id, on: true))
        #expect(result == .confirmed(action: "Allumer le lecteur"))
        #expect(transport.payloads.first?["service_data"]?.objectValue?["entity_id"] == .string(id))
    }

    @Test func lightingToggleUsesDomainAndLatestHAState() async {
        for domain in ["switch", "light"] {
            let id = "\(domain).fixture"
            let entity = HAEntity(entityID: id, state: "off", attributes: [:])
            let (client, transport, store) = makeClient(entity: entity)
            transport.onSend = {
                let service = transport.payloads.last?["service"]?.stringValue
                store.apply(.init(changed: [id: HAEntityChange(state: service == "turn_on" ? "on" : "off")]))
            }
            _ = await client.toggleLighting(entityID: id)
            _ = await client.toggleLighting(entityID: id)
            #expect(transport.payloads.map { $0["domain"] } == [.string(domain), .string(domain)])
            #expect(transport.payloads.map { $0["service"] } == [.string("turn_on"), .string("turn_off")])
            #expect(store.entity(id: id)?.state == "off")
        }
    }

    @Test func lightingToggleRejectsUnknownUnavailableAndMissingEntities() async {
        for state in ["unknown", "unavailable"] {
            let entity = HAEntity(entityID: "light.desk", state: state, attributes: [:])
            let (client, transport, _) = makeClient(entity: entity)
            _ = await client.toggleLighting(entityID: entity.entityID)
            _ = await client.toggleLighting(entityID: "light.missing")
            #expect(transport.payloads.isEmpty)
        }
    }

    @Test func brightnessConversionPreservesUnknownAndFullRange() {
        var entity = light()
        #expect(LightingBrightness.value(entity: entity) == nil)
        for (raw, percent) in [(0, 0), (128, 50), (255, 100)] {
            entity.attributes["brightness"] = .number(Double(raw))
            #expect(LightingBrightness.value(entity: entity) == Double(raw))
            #expect(LightingBrightness.percentage(Double(raw)) == percent)
        }
        for invalid in [-1.0, 256, .infinity, .nan] {
            entity.attributes["brightness"] = .number(invalid)
            #expect(LightingBrightness.value(entity: entity) == nil)
        }
        entity.state = "unknown"
        #expect(LightingBrightness.value(entity: entity) == nil)
    }

    @Test func finalBrightnessSurvivesAnActiveSendAndIntermediateValuesAreCoalesced() async {
        let (client, transport, store) = makeClient(entity: light())
        let gate = CommandSendGate()
        transport.beforeReturn = { await gate.wait() }
        transport.onSend = {
            let value = transport.payloads.last?["service_data"]?.objectValue?["brightness"] ?? .number(0)
            store.apply(.init(changed: ["light.desk": HAEntityChange(state: "on", attributes: ["brightness": value])]))
        }
        client.flushBrightness(entityID: "light.desk", brightness: 50)
        await waitUntil { transport.payloads.count == 1 }
        client.scheduleBrightness(entityID: "light.desk", brightness: 80)
        client.scheduleBrightness(entityID: "light.desk", brightness: 120)
        client.flushBrightness(entityID: "light.desk", brightness: 230)
        #expect(transport.payloads.count == 1)
        await gate.releaseAll()
        await waitUntil { transport.payloads.count == 2 }
        #expect(transport.payloads.last?["service_data"]?.objectValue?["brightness"] == .number(230))
        await waitUntil { client.statuses["light.desk"] == .confirmed(action: "Allumer") }
        #expect(store.entity(id: "light.desk")?.attributes["brightness"] == .number(230))
    }

    @Test func offWaitsForActiveBrightnessAndInvalidatesAllOlderQueuedValues() async {
        let (client, transport, store) = makeClient(entity: light())
        let gate = CommandSendGate()
        transport.beforeReturn = { await gate.wait() }
        transport.onSend = {
            let off = transport.payloads.last?["service"] == .string("turn_off")
            store.apply(.init(changed: ["light.desk": HAEntityChange(
                state: off ? "off" : "on", attributes: ["brightness": .number(50)]
            )]))
        }
        client.flushBrightness(entityID: "light.desk", brightness: 50)
        await waitUntil { transport.payloads.count == 1 }
        client.flushBrightness(entityID: "light.desk", brightness: 230)
        let off = Task { await client.execute(.lightTurnOff(entityID: "light.desk")) }
        await Task.yield()
        #expect(transport.payloads.count == 1)
        await gate.releaseAll()
        _ = await off.value
        // Drain any already scheduled worker; there must be no subsequent turn_on.
        for _ in 0..<20 { await Task.yield() }
        #expect(transport.payloads.map { $0["service"] } == [.string("turn_on"), .string("turn_off")])
        #expect(store.entity(id: "light.desk")?.state == "off")
    }

    @Test func brightnessRequiresTheRequestedValueForConfirmation() async {
        let (client, transport, store) = makeClient(entity: light())
        transport.onSend = {
            store.apply(.init(changed: ["light.desk": HAEntityChange(state: "on", attributes: ["brightness": .number(10)])]))
        }
        let result = await client.execute(.lightTurnOn(entityID: "light.desk", parameters: .init(brightness: 200)))
        if case .uncertain = result {} else { Issue.record("Un état ON avec une autre intensité ne confirme pas la valeur demandée") }
    }

    @Test func zeroBrightnessConfirmsOffAndNetworkFailureDoesNotInventState() async {
        let (client, transport, store) = makeClient(entity: light())
        transport.onSend = {
            store.apply(.init(changed: ["light.desk": HAEntityChange(state: "off", lastUpdated: Date(timeIntervalSince1970: 3))]))
        }
        let result = await client.execute(.lightTurnOn(entityID: "light.desk", parameters: .init(brightness: 0)))
        #expect(result == .confirmed(action: "Allumer"))
        transport.error = HARouterError.disconnected
        let failed = await client.toggleLighting(entityID: "light.desk")
        if case .uncertain = failed {} else { Issue.record("Résultat réseau présenté comme confirmé") }
        #expect(store.entity(id: "light.desk")?.state == "off")
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Condition non atteinte")
    }

    private func makeClient(
        entity: HAEntity, clock: any HACommandClock = ImmediateCommandClock()
    ) -> (HACommandClient, CommandTransportStub, HAEntityStore) {
        let store = HAEntityStore(); store.replace(with: [entity])
        let transport = CommandTransportStub()
        return (HACommandClient(
            connection: transport, store: store, clock: clock,
            responseTimeout: .milliseconds(10), confirmationTimeout: .milliseconds(1),
            brightnessDebounce: .milliseconds(1)
        ), transport, store)
    }

    private func light() -> HAEntity {
        HAEntity(
            entityID: "light.desk", state: "off",
            attributes: [
                "supported_color_modes": .array([.string("color_temp"), .string("rgb")]),
                "min_color_temp_kelvin": .number(2_000), "max_color_temp_kelvin": .number(6_500)
            ], lastUpdated: Date(timeIntervalSince1970: 1)
        )
    }
}

@MainActor
private final class CommandTransportStub: HAEntityCommanding {
    var activeSessionID: UUID? = UUID()
    var payloads: [[String: JSONValue]] = []
    var error: Error?
    var onSend: (() -> Void)?
    var beforeReturn: (() async -> Void)?
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> { AsyncStream { _ in } }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        #expect(type == "call_service")
        payloads.append(payload)
        if let error { throw error }
        onSend?()
        await beforeReturn?()
        return HACommandResponse(id: payloads.count, success: true, result: .object([:]), errorCode: nil, errorMessage: nil)
    }
    func subscribe(
        type: String, payload: [String: JSONValue], timeout: Duration,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse { throw HARouterError.rejected("unused") }
}

private struct ImmediateCommandClock: HACommandClock {
    func sleep(for duration: Duration) async throws { try Task.checkCancellation() }
}

private actor ControlledCommandClock: HACommandClock {
    private var continuations: [CheckedContinuation<Void, Error>] = []
    var pendingCount: Int { continuations.count }
    func sleep(for duration: Duration) async throws {
        try await withCheckedThrowingContinuation { continuations.append($0) }
    }
    func releaseAll() {
        let pending = continuations; continuations.removeAll()
        for continuation in pending { continuation.resume() }
    }
}

private actor CommandSendGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var released = false
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuations.append($0) }
    }
    func releaseAll() {
        released = true
        let pending = continuations; continuations.removeAll()
        for continuation in pending { continuation.resume() }
    }
}
