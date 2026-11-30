import Foundation
import Observation
import Testing
@testable import Dboard

@MainActor
struct LightingCommandCoordinatorTests {
    private func setup(clock: any HACommandClock = ContinuousHACommandClock(), diagnostics: LightingDiagnostics = LightingDiagnostics()) -> (LightingCommandCoordinator, LightingTransport, HAEntityStore) {
        let store = HAEntityStore()
        store.replace(with: ["light.a", "light.b"].map {
            HAEntity(entityID: $0, state: "off", attributes: ["supported_color_modes": .array([.string("brightness")])])
        })
        let transport = LightingTransport()
        return (LightingCommandCoordinator(connection: transport, store: store, clock: clock, diagnostics: diagnostics), transport, store)
    }
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<1000 { if condition() { return }; await Task.yield() }
        #expect(condition())
    }
    private func confirm(_ store: HAEntityStore, id: String = "light.a", state: String, brightness: Int? = nil) {
        var change = HAEntityChange(state: state)
        if let brightness { change.attributes["brightness"] = .number(Double(brightness)) }
        store.apply(.init(changed: [id: change]))
    }

    @Test func diagnosticIsOffByDefaultAndNeverResurrectsAfterDisabling() {
        let diagnostics = LightingDiagnostics()
        #expect(diagnostics.userActionTime() == nil)
        #expect(diagnostics.begin(entityID: "light.a", on: true, brightness: nil, inputAt: nil, replacing: nil) == nil)
        diagnostics.setEnabled(true)
        let id = diagnostics.begin(entityID: "light.a", on: true, brightness: nil, inputAt: nil, replacing: nil)
        diagnostics.setEnabled(false)
        diagnostics.acknowledged(id, response: .init(id: 1, success: true, result: nil, errorCode: nil, errorMessage: nil))
        #expect(diagnostics.samples.isEmpty)
    }

    @Test func diagnosticUsesMonotonicStagesAndCapturesStateBeforeAcknowledgment() async throws {
        var time = ContinuousClock.now
        let origin = time
        let diagnostics = LightingDiagnostics(now: { time })
        diagnostics.setEnabled(true)
        let (_, transport, store) = setup()
        let t0 = diagnostics.userActionTime()
        time = time.advanced(by: .milliseconds(2))
        let id = try #require(diagnostics.begin(entityID: "light.a", on: true, brightness: nil, inputAt: t0, replacing: nil))
        time = time.advanced(by: .milliseconds(3))
        diagnostics.sent(id, store: store, connection: transport, session: try #require(transport.activeSessionID))
        time = time.advanced(by: .milliseconds(40))
        store.apply(.init(changed: ["light.a": .init(state: "on", context: HAContext(id: "context-a", parentID: nil, userID: nil))]))
        await until { diagnostics.samples.first?.t4 != nil }
        time = time.advanced(by: .milliseconds(20))
        diagnostics.acknowledged(id, response: .init(id: 1, success: true,
            result: .object(["context": .object(["id": .string("context-a")])]), errorCode: nil, errorMessage: nil))
        diagnostics.finish(id, as: .confirmed)
        let sample = try #require(diagnostics.samples.first)
        #expect(sample.t0 == origin)
        #expect(sample.t0.duration(to: sample.t1) == .milliseconds(2))
        #expect(sample.t2?.duration(to: try #require(sample.t3)) == .milliseconds(60))
        #expect(sample.acknowledgmentToState == .milliseconds(-20))
        #expect(sample.evidence == .correlated)
    }

    @Test func diagnosticDoesNotInventAnEventForAnAlreadyConformingState() throws {
        let diagnostics = LightingDiagnostics(); diagnostics.setEnabled(true)
        let (_, transport, store) = setup()
        let id = try #require(diagnostics.begin(entityID: "light.a", on: false, brightness: nil, inputAt: nil, replacing: nil))
        diagnostics.sent(id, store: store, connection: transport, session: try #require(transport.activeSessionID))
        diagnostics.acknowledged(id, response: .init(id: 1, success: true, result: nil, errorCode: nil, errorMessage: nil))
        diagnostics.finish(id, as: .confirmed)
        #expect(diagnostics.samples.first?.t4 == nil)
        #expect(diagnostics.samples.first?.evidence == .alreadyConforming)
    }

    @Test func diagnosticPreservesReplacementDespiteLateReplyAndCountsChain() throws {
        let diagnostics = LightingDiagnostics(); diagnostics.setEnabled(true)
        let old = try #require(diagnostics.begin(entityID: "light.a", on: true, brightness: nil, inputAt: nil, replacing: nil))
        let new = try #require(diagnostics.begin(entityID: "light.a", on: false, brightness: nil, inputAt: nil, replacing: old))
        diagnostics.acknowledged(old, response: .init(id: 1, success: true, result: nil, errorCode: nil, errorMessage: nil))
        diagnostics.finish(old, as: .confirmed)
        #expect(diagnostics.samples.first(where: { $0.id == old })?.outcome == .replaced)
        #expect(diagnostics.samples.first(where: { $0.id == new })?.replacements == 1)
        #expect(diagnostics.samples.first(where: { $0.id == new })?.t3 == nil)
    }

    @Test func diagnosticHistoryIsBoundedAndPreservesTimeoutReason() throws {
        let diagnostics = LightingDiagnostics(); diagnostics.setEnabled(true)
        for _ in 0..<40 { _ = diagnostics.begin(entityID: "light.a", on: true, brightness: 100, inputAt: nil, replacing: nil) }
        #expect(diagnostics.samples.count == 32)
        let id = try #require(diagnostics.samples.first?.id)
        diagnostics.failed(id, error: HARouterError.timeout)
        diagnostics.finish(id, as: .uncertain)
        #expect(diagnostics.samples.first?.outcome == .timeout)
        #expect(diagnostics.samples.first?.brightness == 100)
        diagnostics.clear()
        #expect(diagnostics.samples.isEmpty)
    }

    @Test func diagnosticDoesNotTreatOtherEntityEventsAsConfirmation() async throws {
        let diagnostics = LightingDiagnostics(); diagnostics.setEnabled(true)
        let (_, transport, store) = setup()
        let id = try #require(diagnostics.begin(entityID: "light.a", on: true, brightness: nil, inputAt: nil, replacing: nil))
        diagnostics.sent(id, store: store, connection: transport, session: try #require(transport.activeSessionID))
        confirm(store, id: "light.b", state: "on")
        for _ in 0..<20 { await Task.yield() }
        #expect(diagnostics.samples.first?.t4 == nil)
        diagnostics.finish(id, as: .uncertain)
    }

    @Test func diagnosticRetainsTransientStateWithoutWaitingForSwiftUI() throws {
        let diagnostics = LightingDiagnostics(); diagnostics.setEnabled(true)
        let (_, transport, store) = setup()
        let id = try #require(diagnostics.begin(entityID: "light.a", on: true, brightness: nil, inputAt: nil, replacing: nil))
        diagnostics.sent(id, store: store, connection: transport, session: try #require(transport.activeSessionID))
        confirm(store, state: "on")
        confirm(store, state: "off") // Both events in one MainActor turn; final snapshot alone would miss ON.
        #expect(diagnostics.samples.first?.t4 != nil)
        #expect(diagnostics.samples.first?.evidence == .compatible)
        diagnostics.finish(id, as: .uncertain)
    }

    @Test func enabledDiagnosticMeasuresIndependentConcurrentCommands() async {
        let diagnostics = LightingDiagnostics(); diagnostics.setEnabled(true)
        let (client, transport, store) = setup(diagnostics: diagnostics)
        client.toggle(entityID: "light.a", inputAt: diagnostics.userActionTime())
        client.toggle(entityID: "light.b", inputAt: diagnostics.userActionTime())
        await until { transport.calls.count == 2 }
        #expect(diagnostics.samples.allSatisfy { $0.t2 != nil && $0.t3 == nil })
        confirm(store, state: "on"); confirm(store, id: "light.b", state: "on")
        transport.complete(1); transport.complete(0)
        await until { client.intentions.isEmpty }
        #expect(diagnostics.samples.count == 2)
        #expect(diagnostics.samples.allSatisfy { $0.outcome == .confirmed && $0.t3 != nil && $0.t4 != nil })
        diagnostics.setEnabled(false)
    }

    @Test func rapidOnOffOnKeepsLastIntentionWithoutConcurrentCalls() async {
        let (client, transport, store) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        client.toggle(entityID: "light.a"); client.toggle(entityID: "light.a")
        #expect(client.intentions["light.a"]?.on == true)
        #expect(transport.calls.count == 1)
        transport.complete(0)
        await until { transport.calls.count == 2 }
        #expect(transport.calls[1].payload["service"] == .string("turn_on"))
        confirm(store, state: "on"); transport.complete(1)
        await until { client.intentions["light.a"] == nil }
        #expect(client.statuses["light.a"] == .confirmed(action: "Allumer"))
    }

    @Test func doubleTapSendsOffAfterFirstAcknowledgment() async {
        let (client, transport, _) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        client.toggle(entityID: "light.a")
        transport.complete(0)
        await until { transport.calls.count == 2 }
        #expect(transport.calls[1].payload["service"] == .string("turn_off"))
        transport.complete(1) // Already OFF + acknowledged idempotent set is valid.
        await until { client.intentions["light.a"] == nil }
    }

    @Test func independentEntitiesHaveNoGlobalLockAndResponsesMayBeReversed() async {
        let (client, transport, store) = setup()
        client.toggle(entityID: "light.a"); client.toggle(entityID: "light.b")
        await until { transport.calls.count == 2 }
        confirm(store, id: "light.b", state: "on"); confirm(store, state: "on")
        transport.complete(1); transport.complete(0)
        await until { client.intentions.isEmpty }
        #expect(client.statuses["light.b"] == .confirmed(action: "Allumer"))
    }

    @Test func supersededRejectionDoesNotReplaceNewerIntention() async {
        let (client, transport, _) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        client.toggle(entityID: "light.a")
        transport.complete(0, error: HARouterError.rejected("refused"))
        await until { transport.calls.count == 2 }
        #expect(client.intentions["light.a"]?.on == false)
        transport.complete(1)
        await until { client.intentions.isEmpty }
        #expect(client.statuses["light.a"] == .confirmed(action: "Éteindre"))
    }

    @Test func networkFailureDiscardsQueueWithoutRetry() async {
        await checkUncertain(HARouterError.disconnected)
    }
    @Test func timeoutDiscardsQueueWithoutRetry() async {
        await checkUncertain(HARouterError.timeout)
    }
    private func checkUncertain(_ error: HARouterError) async {
        let (client, transport, _) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        client.toggle(entityID: "light.a")
        transport.complete(0, error: error)
        await until { client.intentions.isEmpty }
        #expect(transport.calls.count == 1)
        if case .uncertain = client.statuses["light.a"] {} else { Issue.record("Missing uncertain result") }
    }

    @Test func reconnectionDoesNotReplayOldQueueOrOverwriteNewSession() async {
        let (client, transport, store) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        transport.activeSessionID = nil; store.markStale()
        transport.activeSessionID = UUID(); store.replace(with: [HAEntity(entityID: "light.a", state: "off", attributes: [:])])
        client.toggle(entityID: "light.a")
        transport.complete(0, error: HARouterError.disconnected)
        await until { transport.calls.count == 2 }
        confirm(store, state: "on"); transport.complete(1)
        await until { client.intentions.isEmpty }
        #expect(client.statuses["light.a"] == .confirmed(action: "Allumer"))
    }

    @Test func sliderPercentageConversionNeverProducesOffBrightness() {
        #expect(LightingBrightness.commandValue(percentage: 1) == 3)
        #expect(LightingBrightness.commandValue(percentage: 100) == 255)
        for percent in 1...100 {
            let raw = LightingBrightness.commandValue(percentage: Double(percent))
            #expect(raw >= 3)
            #expect(LightingBrightness.percentage(Double(raw)) == percent)
        }
        for invalid in [-100.0, 0, .nan, -.infinity, .infinity] {
            #expect(LightingBrightness.commandValue(percentage: invalid) == 3)
            #expect(LightingBrightness.commandValue(invalid) == 3)
        }
        #expect(LightingBrightness.commandValue(percentage: 101) == 255)
        #expect(LightingBrightness.commandValue(300) == 255)
    }

    @Test(arguments: [UInt8(0), 1, 2, 3, 255])
    func brightnessFlushAlwaysTurnsOnWithNonzeroPayload(raw: UInt8) async {
        let (client, transport, store) = setup()
        client.flushBrightness(entityID: "light.a", brightness: raw)
        let expected = max(UInt8(3), raw)
        #expect(client.intentions["light.a"]?.on == true)
        await until { transport.calls.count == 1 }
        #expect(transport.calls[0].payload["service"] == .string("turn_on"))
        #expect(transport.calls[0].payload["service_data"]?.objectValue?["brightness"] == .number(Double(expected)))
        confirm(store, state: "on", brightness: Int(expected)); transport.complete(0)
        await until { client.intentions.isEmpty }
        #expect(transport.calls.count == 1)
    }

    @Test func scheduledZeroBrightnessUsesMinimumWithoutTurningOff() async {
        let clock = LightingGateClock()
        let (client, transport, store) = setup(clock: clock)
        client.scheduleBrightness(entityID: "light.a", brightness: 0)
        #expect(client.intentions["light.a"]?.on == true)
        #expect(client.intentions["light.a"]?.brightness == 3)
        await clock.release()
        await until { transport.calls.count == 1 }
        #expect(transport.calls[0].payload["service"] == .string("turn_on"))
        #expect(transport.calls[0].payload["service_data"]?.objectValue?["brightness"] == .number(3))
        confirm(store, state: "on", brightness: 3); transport.complete(0)
        await until { client.intentions.isEmpty }
    }

    @Test func brightnessPresentationAndStateUpdatesDoNotSendCommands() async {
        let (client, transport, store) = setup()
        confirm(store, state: "off", brightness: 0)
        let actual = LightingBrightness.value(entity: store.entity(id: "light.a"))
        #expect(actual == 0)
        #expect(LightingBrightness.commandValue(actual ?? 0) == 3)
        confirm(store, state: "off", brightness: 128)
        #expect(LightingBrightness.value(entity: store.entity(id: "light.a")) == 128)
        for _ in 0..<20 { await Task.yield() }
        #expect(transport.calls.isEmpty)
        #expect(client.intentions.isEmpty)
        #expect(store.entity(id: "light.a")?.state == "off")
    }

    @Test func finalBrightnessSurvivesAnActiveCall() async {
        let (client, transport, store) = setup()
        client.flushBrightness(entityID: "light.a", brightness: 30)
        await until { transport.calls.count == 1 }
        client.flushBrightness(entityID: "light.a", brightness: 80)
        client.flushBrightness(entityID: "light.a", brightness: 190)
        transport.complete(0)
        await until { transport.calls.count == 2 }
        #expect(transport.calls[1].payload["service_data"]?.objectValue?["brightness"] == .number(190))
        confirm(store, state: "on", brightness: 190); transport.complete(1)
        await until { client.intentions.isEmpty }
    }

    @Test func cancelledDebounceNeverSendsItsValue() async {
        let clock = LightingGateClock()
        let (client, transport, _) = setup(clock: clock)
        client.scheduleBrightness(entityID: "light.a", brightness: 50)
        client.cancelScheduledBrightness(entityID: "light.a")
        await clock.release()
        for _ in 0..<20 { await Task.yield() }
        #expect(transport.calls.isEmpty)
        #expect(client.intentions.isEmpty)
    }

    @Test func debounceRetainsOnlyLastValueAndFlushBypassesDeadline() async {
        let clock = LightingGateClock()
        let (client, transport, store) = setup(clock: clock)
        client.scheduleBrightness(entityID: "light.a", brightness: 20)
        client.scheduleBrightness(entityID: "light.a", brightness: 120)
        client.flushBrightness(entityID: "light.a", brightness: 220)
        await until { transport.calls.count == 1 }
        #expect(transport.calls[0].payload["service_data"]?.objectValue?["brightness"] == .number(220))
        confirm(store, state: "on", brightness: 220); transport.complete(0)
        await until { client.intentions.isEmpty }
        await clock.release()
        for _ in 0..<20 { await Task.yield() }
        #expect(transport.calls.count == 1)
    }

    @Test func acknowledgmentAloneDoesNotConfirmAnUnchangedOffState() async {
        let (client, transport, store) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        transport.complete(0)
        await until { client.statuses["light.a"] == .accepted(action: "Allumer") }
        #expect(client.intentions["light.a"] != nil)
        confirm(store, state: "on")
        await until { client.intentions.isEmpty }
        #expect(client.statuses["light.a"] == .confirmed(action: "Allumer"))
    }

    @Test func newIntentionInterruptsConfirmationWithoutWaitingForItsDeadline() async {
        let (client, transport, _) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        transport.complete(0)
        await until { client.statuses["light.a"] == .accepted(action: "Allumer") }
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 2 }
        #expect(transport.calls[1].payload["service"] == .string("turn_off"))
        transport.complete(1)
        await until { client.intentions.isEmpty }
    }

    @Test func actualServiceRefusalIsDisplayedWithoutRetry() async {
        let (client, transport, _) = setup()
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        transport.complete(0, error: HARouterError.rejected("permission denied"))
        await until { client.intentions.isEmpty }
        #expect(transport.calls.count == 1)
        if case .failed = client.statuses["light.a"] {} else { Issue.record("Refusal was hidden") }
    }

    @Test func confirmationTimeoutIsNotSuccess() async {
        let clock = LightingGateClock()
        let (client, transport, _) = setup(clock: clock)
        client.toggle(entityID: "light.a")
        await until { transport.calls.count == 1 }
        transport.complete(0)
        await until { client.statuses["light.a"] == .accepted(action: "Allumer") }
        await clock.release()
        await until { client.intentions.isEmpty }
        if case .uncertain = client.statuses["light.a"] {} else { Issue.record("False confirmation") }
    }
}

@MainActor @Observable
private final class LightingTransport: HAEntityCommanding {
    var activeSessionID: UUID? = UUID()
    struct Call { let payload: [String: JSONValue]; let continuation: CheckedContinuation<HACommandResponse, Error> }
    var calls: [Call] = []
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        try await withCheckedThrowingContinuation { calls.append(.init(payload: payload, continuation: $0)) }
    }
    func complete(_ index: Int, error: Error? = nil) {
        if let error { calls[index].continuation.resume(throwing: error) }
        else { calls[index].continuation.resume(returning: .init(id: index, success: true, result: nil, errorCode: nil, errorMessage: nil)) }
    }
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> { AsyncStream { _ in } }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse { throw HARouterError.rejected("unused") }
}
private actor LightingGateClock: HACommandClock {
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        if !released { await withCheckedContinuation { waiting.append($0) } }
        try Task.checkCancellation()
    }
    func release() { released = true; let pending = waiting; waiting.removeAll(); for item in pending { item.resume() } }
}
