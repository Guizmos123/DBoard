import Foundation
import Testing
@testable import Dboard

@MainActor
struct HAAlarmoReliabilityTests {
    @Test func correlatedPINFailureIsNotConfusedWithAnUnrelatedEvent() async {
        let (client, transport, store) = fixture()
        transport.onCommand = { context in
            transport.failure(context: context + 1, reason: "invalid_code")
            transport.failure(context: context, reason: "invalid_code", entityID: "alarm_control_panel.other")
            transport.failure(context: context, reason: "open_sensors", command: "arm_night")
            transport.failure(context: context, reason: "invalid_code")
        }
        let result = await client.execute(.alarmArmHome(entityID: transport.entityID), alarmCode: HAAlarmCode("fixture-code"))
        #expect(result == .failed(action: "Activer le mode Présence", message: HAAlarmoFeedback.invalidCode))
        #expect(store.entity(id: transport.entityID)?.state == "disarmed")
        #expect(!client.isInProgress(entityID: transport.entityID))
        #expect(transport.commandCount == 1)
        #expect(HAAlarmoFeedback.allowsCodeRetry(result))
    }

    @Test func positiveServiceResponseAloneDoesNotConfirmPINAcceptance() async {
        let (client, transport, _) = fixture(clock: AlarmoImmediateTimeout())
        let result = await client.execute(.alarmArmHome(entityID: transport.entityID), alarmCode: HAAlarmCode("fixture-code"))
        if case .uncertain = result {} else { Issue.record("Un appel de service réussi ne confirme pas le PIN") }
        #expect(!client.isInProgress(entityID: transport.entityID))
        #expect(transport.commandCount == 1)
    }

    @Test func exitDelayReturnsPromptlyWhileSharedLockRemainsUntilFinalHAState() async {
        let (client, transport, store) = fixture()
        transport.onCommand = { context in
            transport.success(context: context)
            store.apply(.init(changed: [transport.entityID: .init(state: "arming", attributes: ["arm_mode": .string("armed_home")])]))
        }
        let result = await client.execute(.alarmArmHome(entityID: transport.entityID), alarmCode: HAAlarmCode("fixture-code"))
        #expect(result == .accepted(action: "Armement en cours · temporisation de sortie"))
        #expect(store.retainedEntityIDs.contains(transport.entityID))
        #expect(client.isInProgress(entityID: transport.entityID))
        _ = await client.execute(.alarmArmHome(entityID: transport.entityID), alarmCode: HAAlarmCode("another-fixture"))
        #expect(transport.commandCount == 1)
        store.apply(.init(changed: [transport.entityID: .init(state: "armed_home")]))
        await waitUntil { !client.isInProgress(entityID: transport.entityID) }
        #expect(client.statuses[transport.entityID] == .confirmed(action: "Activer le mode Présence"))
        #expect(!store.retainedEntityIDs.contains(transport.entityID))
        await waitUntil { transport.unsubscribeCount == 2 }
    }

    @Test func correlatedBlockingSensorsAndPermissionFailuresHaveSpecificFeedback() async {
        for (reason, message) in [("open_sensors", HAAlarmoFeedback.openSensors), ("not_allowed", HAAlarmoFeedback.notAllowed)] {
            let (client, transport, _) = fixture()
            transport.onCommand = { context in transport.failure(context: context, reason: reason) }
            let result = await client.execute(.alarmArmHome(entityID: transport.entityID), alarmCode: HAAlarmCode("fixture-code"))
            #expect(result == .failed(action: "Activer le mode Présence", message: message))
            #expect(!client.isInProgress(entityID: transport.entityID))
        }
    }

    @Test func disconnectionDuringExitDelayReleasesLockAndSubscriptions() async {
        let (client, transport, store) = fixture()
        transport.onCommand = { _ in
            store.apply(.init(changed: [transport.entityID: .init(state: "arming", attributes: ["arm_mode": .string("armed_home")])]))
        }
        _ = await client.execute(.alarmArmHome(entityID: transport.entityID), alarmCode: HAAlarmCode("fixture-code"))
        #expect(client.isInProgress(entityID: transport.entityID))
        transport.activeSessionID = nil
        store.markStale()
        await waitUntil { !client.isInProgress(entityID: transport.entityID) }
        if case .uncertain = client.statuses[transport.entityID] {} else { Issue.record("Résultat réseau inconnu attendu") }
        #expect(!store.retainedEntityIDs.contains(transport.entityID))
    }

    @Test func cancellationWhileAwaitingConfirmationCleansUpTheSharedOperation() async {
        let (client, transport, _) = fixture()
        let operation = Task { @MainActor in
            await client.execute(.alarmArmHome(entityID: transport.entityID), alarmCode: HAAlarmCode("fixture-code"))
        }
        await waitUntil { transport.commandCount == 1 }
        operation.cancel()
        let result = await operation.value
        if case .uncertain = result {} else { Issue.record("Une annulation ne doit pas confirmer l’état") }
        #expect(!client.isInProgress(entityID: transport.entityID))
        await waitUntil { transport.unsubscribeCount == 2 }
        #expect(transport.commandCount == 1)
    }

    @Test func disarmingWithoutCodeRemainsAvailableWhenHAExplicitlyAllowsIt() async {
        let (client, transport, store) = fixture()
        store.apply(.init(changed: [transport.entityID: .init(state: "armed_home", attributes: ["code_format": .null])]))
        transport.onCommand = { _ in store.apply(.init(changed: [transport.entityID: .init(state: "disarmed")])) }
        let result = await client.execute(.alarmDisarm(entityID: transport.entityID))
        #expect(result == .confirmed(action: "Désarmer"))
        #expect(!client.isInProgress(entityID: transport.entityID))
    }

    private func fixture(clock: any HACommandClock = ContinuousHACommandClock()) -> (HACommandClient, AlarmoTransportFixture, HAEntityStore) {
        let transport = AlarmoTransportFixture()
        let store = HAEntityStore()
        store.replace(with: [HAEntity(entityID: transport.entityID, state: "disarmed", attributes: [
            "supported_features": .number(5), "code_format": .string("text"), "code_arm_required": .bool(true)
        ])])
        return (HACommandClient(connection: transport, store: store, clock: clock), transport, store)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1_000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("Condition non atteinte")
    }
}

@MainActor
private final class AlarmoTransportFixture: HAEntityCommanding {
    let entityID = "alarm_control_panel.alarmo"
    var activeSessionID: UUID? = UUID()
    var onCommand: ((Int) -> Void)?
    var commandCount = 0
    var unsubscribeCount = 0
    private var nextID = 0
    private var handlers: [String: WebSocketMessageRouter.EventHandler] = [:]

    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> { AsyncStream { _ in } }

    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        if type == "get_services" { return response(.object(["alarmo": .object(["arm": .object([:]), "disarm": .object([:])])])) }
        if type == "unsubscribe_events" { unsubscribeCount += 1; return response(.null) }
        #expect(type == "call_service")
        #expect(payload["domain"] == .string("alarmo"))
        let data = payload["service_data"]?.objectValue ?? [:]
        if payload["service"] == .string("arm") {
            #expect(data["mode"] == .string("home"))
            #expect(data["force"] == .bool(false))
            #expect(data["skip_delay"] == .bool(false))
        } else {
            #expect(payload["service"] == .string("disarm"))
            #expect(data["code"] == nil)
            #expect(data["mode"] == nil)
        }
        commandCount += 1
        if let context = data["context_id"]?.intValue { onCommand?(context) }
        return response(.object([:]))
    }

    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
                   eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        handlers[payload["event_type"]?.stringValue ?? ""] = eventHandler
        return response(.null)
    }

    func failure(context: Int, reason: String, entityID: String = "alarm_control_panel.alarmo", command: String = "arm_home") {
        handlers["alarmo_failed_to_arm"]?(.object([
            "event_type": .string("alarmo_failed_to_arm"), "data": .object([
                "entity_id": .string(entityID), "context_id": .number(Double(context)),
                "command": .string(command), "reason": .string(reason)
            ])
        ]))
    }

    func success(context: Int) {
        handlers["alarmo_command_success"]?(.object([
            "event_type": .string("alarmo_command_success"), "data": .object([
                "entity_id": .string(entityID), "context_id": .number(Double(context)),
                "action": .string("arm"), "mode": .string("home"), "delay": .number(30)
            ])
        ]))
    }

    private func response(_ result: JSONValue) -> HACommandResponse {
        nextID += 1
        return .init(id: nextID, success: true, result: result, errorCode: nil, errorMessage: nil)
    }
}

private struct AlarmoImmediateTimeout: HACommandClock {
    func sleep(for duration: Duration) async throws { try Task.checkCancellation() }
}
