import Foundation
import Observation

nonisolated struct HALightCapabilities: Equatable, Sendable {
    let supportsBrightness: Bool
    let supportsColorTemperature: Bool
    let supportsColor: Bool
    let minimumColorTemperature: Int?
    let maximumColorTemperature: Int?

    init(entity: HAEntity) {
        let modes = Set(entity.attributes["supported_color_modes"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        supportsBrightness = !modes.isDisjoint(with: ["brightness", "color_temp", "hs", "xy", "rgb", "rgbw", "rgbww", "white"])
        supportsColorTemperature = modes.contains("color_temp")
        supportsColor = !modes.isDisjoint(with: ["hs", "xy", "rgb", "rgbw", "rgbww"])
        minimumColorTemperature = entity.attributes["min_color_temp_kelvin"]?.intValue
        maximumColorTemperature = entity.attributes["max_color_temp_kelvin"]?.intValue
    }
}

nonisolated struct HARGBColor: Equatable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
}

nonisolated struct HALightTurnOnParameters: Equatable, Sendable {
    var brightness: UInt8?
    var colorTemperatureKelvin: Int?
    var color: HARGBColor?

    init(brightness: UInt8? = nil, colorTemperatureKelvin: Int? = nil, color: HARGBColor? = nil) {
        self.brightness = brightness
        self.colorTemperatureKelvin = colorTemperatureKelvin
        self.color = color
    }
}

nonisolated enum HACommand: Equatable, Sendable {
    case lightTurnOn(entityID: String, parameters: HALightTurnOnParameters = .init())
    case lightTurnOff(entityID: String)
    case switchTurnOn(entityID: String)
    case switchTurnOff(entityID: String)
    case fanTurnOn(entityID: String)
    case fanTurnOff(entityID: String)
    case mediaPlayerPower(entityID: String, on: Bool)
    case mediaPlayerTransport(entityID: String, action: HAMediaTransportAction)
    case inputBooleanTurnOff(entityID: String)
    case coverOpen(entityID: String)
    case coverClose(entityID: String)
    case sceneTurnOn(entityID: String)
    case scriptTurnOn(entityID: String)
    case updateInstall(entityID: String, backup: Bool?)
    case updateSkip(entityID: String, version: String)
    case dismissPersistentNotification(notificationID: String)
    case alarmArmHome(entityID: String)
    case alarmArmNight(entityID: String)
    case alarmDisarm(entityID: String)

    var entityID: String {
        switch self {
        case let .lightTurnOn(id, _), let .lightTurnOff(id), let .switchTurnOn(id),
             let .switchTurnOff(id), let .fanTurnOn(id), let .fanTurnOff(id), let .inputBooleanTurnOff(id), let .coverOpen(id), let .coverClose(id),
             let .sceneTurnOn(id), let .scriptTurnOn(id),
             let .updateInstall(id, _), let .updateSkip(id, _): id
        case let .alarmArmHome(id), let .alarmArmNight(id), let .alarmDisarm(id), let .mediaPlayerPower(id, _), let .mediaPlayerTransport(id, _): id
        case let .dismissPersistentNotification(id): "persistent_notification.\(id)"
        }
    }
}

nonisolated enum HACommandStatus: Equatable, Sendable {
    case sending(action: String)
    case accepted(action: String)
    case confirmed(action: String)
    case uncertain(action: String, message: String)
    case failed(action: String, message: String)

    var description: String {
        switch self {
        case let .sending(action): "Commande en cours : \(action)"
        case let .accepted(action): "Acceptée par Home Assistant : \(action)"
        case let .confirmed(action): "État confirmé : \(action)"
        case let .uncertain(_, message), let .failed(_, message): message
        }
    }
}

nonisolated enum HACommandError: LocalizedError, Equatable {
    case disconnected, unavailable, incompatibleDomain, unsupportedCapability, invalidParameter
    case alreadyInProgress, permissionDenied, rejected, uncertain, alarmCodeRequired, alarmConfiguration
    case updateNoLongerSkippable

    var errorDescription: String? {
        switch self {
        case .disconnected: "Home Assistant n’est pas connecté."
        case .unavailable: "Cette entité est indisponible."
        case .incompatibleDomain: "Cette commande n’est pas compatible avec l’entité."
        case .unsupportedCapability: "Cette fonction n’est pas prise en charge par cet éclairage."
        case .invalidParameter: "Le paramètre demandé n’est pas valide."
        case .alreadyInProgress: "Une commande est déjà en cours pour cette entité."
        case .permissionDenied: "Home Assistant a refusé cette action faute d’autorisation."
        case .rejected: "Home Assistant a refusé la commande."
        case .uncertain: "Résultat non confirmé. La commande ne sera pas renvoyée automatiquement."
        case .updateNoLongerSkippable: "Cette version ne peut plus être ignorée. Vérifiez la mise à jour proposée."
        case .alarmCodeRequired: HAAlarmoFeedback.requiredCode
        case .alarmConfiguration: "Exigence de code ou configuration Alarmo inconnue. Aucune commande envoyée."
        }
    }
}

nonisolated protocol HACommandClock: Sendable {
    func sleep(for duration: Duration) async throws
}

nonisolated struct ContinuousHACommandClock: HACommandClock {
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}

/// Resolve only from the current entity; missing attributes are not an opt-out.
enum HAAlarmCodeRequirement {
    case required, notRequired, undetermined

    static func resolve(_ command: HACommand, entity: HAEntity?) -> Self {
        guard let entity, entity.availability == .available else { return .undetermined }
        let format = entity.attributes["code_format"]
        let hasFormat = format?.stringValue.map { !$0.isEmpty } == true
        let explicitlyNoFormat = format == .null
        switch command {
        case .alarmArmHome, .alarmArmNight:
            guard entity.state == "disarmed" else { return .undetermined }
            switch entity.attributes["code_arm_required"]?.boolValue {
            case .some(true): return .required
            case .some(false): return hasFormat ? .undetermined : .notRequired
            case nil: return hasFormat ? .required : .undetermined
            }
        case .alarmDisarm:
            guard ["armed_home", "armed_night", "armed_away", "triggered", "pending"].contains(entity.state) else { return .undetermined }
            if hasFormat { return .required }
            return explicitlyNoFormat ? .notRequired : .undetermined
        default: return .undetermined
        }
    }
}

/// One-shot secret, kept outside commands and observable status/history.
@MainActor
final class HAAlarmCode {
    private var value: String?
    init(_ value: String) { self.value = value }
    func take() -> String? { defer { clear() }; return value }
    func clear() { value = nil }
}

@MainActor
@Observable
final class HACommandClient {
    private(set) var statuses: [String: HACommandStatus] = [:]
    private let connection: any HAEntityCommanding
    private let store: HAEntityStore
    private let clock: any HACommandClock
    private let responseTimeout: Duration
    private let confirmationTimeout: Duration
    private let brightnessDebounce: Duration
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var alarmMonitors: [String: HAAlarmoCommandMonitor] = [:]
    @ObservationIgnored private var generations: [String: Int] = [:]
    @ObservationIgnored private var pendingBrightness: [String: (value: UInt8, session: UUID)] = [:]
    @ObservationIgnored private var brightnessReady: Set<String> = []
    @ObservationIgnored private var brightnessWorkers: Set<String> = []
    @ObservationIgnored private var pendingOff: Set<String> = []
    @ObservationIgnored private var sendWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private var brightnessTasks: [String: Task<Void, Never>] = [:]

    init(
        connection: any HAEntityCommanding,
        store: HAEntityStore,
        clock: any HACommandClock = ContinuousHACommandClock(),
        responseTimeout: Duration = .seconds(10),
        confirmationTimeout: Duration = .seconds(4),
        brightnessDebounce: Duration = .milliseconds(180)
    ) {
        self.connection = connection
        self.store = store
        self.clock = clock
        self.responseTimeout = responseTimeout
        self.confirmationTimeout = confirmationTimeout
        self.brightnessDebounce = brightnessDebounce
    }

    @discardableResult
    func execute(_ command: HACommand, alarmCode: HAAlarmCode? = nil) async -> HACommandStatus {
        let retainsState: Bool
        if case .dismissPersistentNotification = command { retainsState = false } else { retainsState = true }
        if retainsState { store.retainDependency(command.entityID) }
        defer {
            if retainsState { store.releaseDependency(command.entityID) }
            alarmCode?.clear()
        }
        switch command {
        case .alarmArmHome, .alarmArmNight, .alarmDisarm:
            return await executeAlarmo(command, code: alarmCode)
        default: break
        }
        let id = command.entityID
        let confirmsBooleanOff: Bool
        if case .inputBooleanTurnOff = command { confirmsBooleanOff = true } else { confirmsBooleanOff = false }
        let holdsLockThroughConfirmation: Bool
        if case .updateSkip = command { holdsLockThroughConfirmation = true }
        else { holdsLockThroughConfirmation = confirmsBooleanOff }
        var ownsConfirmationLock = false
        defer {
            if ownsConfirmationLock, inFlight.contains(id) { finishSend(entityID: id) }
        }
        let action = Self.actionDescription(command)
        // OFF invalidates unsent brightness and waits for an already transmitted service call.
        // It must be sent after that call, never followed by an older queued brightness.
        let isLightOff: Bool
        if case .lightTurnOff = command { isLightOff = true } else { isLightOff = false }
        if isLightOff {
            guard !pendingOff.contains(id) else {
                return .failed(action: action, message: HACommandError.alreadyInProgress.localizedDescription)
            }
            pendingOff.insert(id)
            cancelScheduledBrightness(entityID: id)
            if inFlight.contains(id) {
                await withCheckedContinuation { sendWaiters[id, default: []].append($0) }
            }
        }
        defer {
            if isLightOff { pendingOff.remove(id) }
        }
        guard !inFlight.contains(id) else {
            return .failed(action: action, message: HACommandError.alreadyInProgress.localizedDescription)
        }
        do {
            var prepared = try prepare(command, alarmCode: alarmCode)
            guard let session = connection.activeSessionID else { return fail(id, action, .disconnected) }
            let baseline = store.entity(id: id)
            let generation = (generations[id] ?? 0) + 1
            generations[id] = generation
            inFlight.insert(id)
            ownsConfirmationLock = holdsLockThroughConfirmation
            statuses[id] = .sending(action: action)
            do {
                _ = try await connection.sendCommand(
                    type: "call_service", payload: prepared.payload, timeout: responseTimeout
                )
            } catch let error as HARouterError {
                if case let .rejected(message) = error {
                    finishSend(entityID: id)
                    let mapped: HACommandError = message.localizedCaseInsensitiveContains("unauthorized")
                        || message.localizedCaseInsensitiveContains("permission") ? .permissionDenied : .rejected
                    return fail(id, action, mapped)
                }
                finishSend(entityID: id)
                return uncertain(id, action)
            } catch {
                finishSend(entityID: id)
                return uncertain(id, action)
            }
            // Release the credential-bearing payload before waiting for entity confirmation.
            prepared.payload = [:]
            if !holdsLockThroughConfirmation { finishSend(entityID: id) }
            statuses[id] = .accepted(action: action)
            guard let expected = prepared.expectedState else { return statuses[id]! }
            let confirmed: Bool
            if confirmsBooleanOff {
                confirmed = await HAInputBooleanOffConfirmation(
                    store: store, connection: connection, entityID: id, session: session,
                    clock: clock, timeout: confirmationTimeout
                ).wait()
            } else {
                confirmed = await awaitConfirmation(
                    entityID: id, expectedState: expected, baseline: baseline,
                    session: session, command: command
                )
            }
            guard generations[id] == generation else {
                return confirmed ? .confirmed(action: action) : .uncertain(
                    action: action, message: HACommandError.uncertain.localizedDescription
                )
            }
            statuses[id] = confirmed
                ? .confirmed(action: action)
                : .uncertain(action: action, message: HACommandError.uncertain.localizedDescription)
            return statuses[id]!
        } catch let error as HACommandError {
            return fail(id, action, error)
        } catch {
            return fail(id, action, .invalidParameter)
        }
    }

    /// Alarm commands keep their shared lock through confirmation and any real exit delay.
    private func executeAlarmo(_ command: HACommand, code: HAAlarmCode?) async -> HACommandStatus {
        let id = command.entityID
        let action = Self.actionDescription(command)
        guard !inFlight.contains(id) else {
            return .failed(action: action, message: HACommandError.alreadyInProgress.localizedDescription)
        }
        guard let session = connection.activeSessionID, store.syncState == .synchronized else {
            return fail(id, action, .disconnected)
        }
        guard let original = store.entity(id: id), original.availability == .available else {
            return fail(id, action, .unavailable)
        }
        let expected: String
        let service: String
        let features = original.attributes["supported_features"]?.intValue ?? 0
        switch command {
        case .alarmArmHome where original.state == "disarmed" && features & 1 != 0:
            expected = "armed_home"; service = "arm"
        case .alarmArmNight where original.state == "disarmed" && features & 4 != 0:
            expected = "armed_night"; service = "arm"
        case .alarmDisarm where ["armed_home", "armed_night", "armed_away", "triggered", "pending"].contains(original.state):
            expected = "disarmed"; service = "disarm"
        default:
            return .failed(action: action, message: HAAlarmoFeedback.notAllowed)
        }
        inFlight.insert(id)
        statuses[id] = .sending(action: action)
        let contextID = Int.random(in: 1...4_503_599_627_370_495) // Exact JSON integer, unrelated to the PIN.
        let monitor = HAAlarmoCommandMonitor(
            connection: connection, store: store, clock: clock, timeout: confirmationTimeout,
            session: session, entityID: id, expectedState: expected, action: action, contextID: contextID
        ) { [weak self] status, terminal in
            guard let self else { return }
            if terminal {
                self.alarmMonitors.removeValue(forKey: id)
                self.finishSend(entityID: id)
            }
            self.statuses[id] = status
        }
        var monitoring = false
        defer {
            if !monitoring { monitor.stop(); finishSend(entityID: id) }
        }
        do {
            try Task.checkCancellation()
            var correlated = false
            // Only the known Alarmo entity is routed to integration-specific services.
            // Other configured alarm panels retain the standard HA service path.
            if id == "alarm_control_panel.alarmo" {
                do {
                    let services = try await connection.sendCommand(type: "get_services", payload: [:], timeout: .seconds(5))
                    if services.result?.objectValue?["alarmo"]?.objectValue?[service] != nil {
                        try await monitor.subscribeForCorrelation()
                        correlated = true
                    }
                } catch {
                    monitor.discardSubscriptions()
                    // No command has been sent: standard HA remains available without PIN diagnostics.
                }
            }
            try Task.checkCancellation()
            guard connection.activeSessionID == session, store.syncState == .synchronized else { throw HACommandError.disconnected }
            guard let current = store.entity(id: id), current.availability == .available,
                  current.state == original.state,
                  ["code_format", "code_arm_required", "supported_features"].allSatisfy({ current.attributes[$0] == original.attributes[$0] }) else {
                throw HACommandError.alarmConfiguration
            }
            var prepared = try prepare(command, alarmCode: code)
            if correlated {
                var data = prepared.payload["service_data"]?.objectValue ?? [:]
                data["context_id"] = .number(Double(contextID))
                if service == "arm" {
                    data["mode"] = .string(expected.replacingOccurrences(of: "armed_", with: ""))
                    data["skip_delay"] = .bool(false)
                    data["force"] = .bool(false)
                }
                prepared.payload["domain"] = .string("alarmo")
                prepared.payload["service"] = .string(service)
                prepared.payload["service_data"] = .object(data)
            }
            try Task.checkCancellation()
            _ = try await connection.sendCommand(type: "call_service", payload: prepared.payload, timeout: responseTimeout)
            prepared.payload = [:]
            try Task.checkCancellation()
            alarmMonitors[id] = monitor
            monitoring = true
            monitor.start()
            return await monitor.result()
        } catch let error as HACommandError {
            return fail(id, action, error)
        } catch let error as HARouterError {
            if let failure = monitor.correlatedFailure {
                statuses[id] = failure
                return failure
            }
            let result: HACommandStatus
            if case let .rejected(message) = error {
                result = .failed(action: action, message: message.localizedCaseInsensitiveContains("unauthorized")
                    || message.localizedCaseInsensitiveContains("permission") ? HAAlarmoFeedback.notAllowed : "Commande refusée par Home Assistant.")
            } else {
                result = .uncertain(action: action, message: "Connexion ou réponse Home Assistant interrompue · résultat Alarmo inconnu.")
            }
            statuses[id] = result
            return result
        } catch {
            let result = HACommandStatus.uncertain(action: action, message: "Suivi de commande interrompu · résultat Alarmo inconnu. Aucun renvoi automatique.")
            statuses[id] = result
            return result
        }
    }

    /// Debounce only unsent values. A running request is never cancelled by another slider event.
    func scheduleBrightness(entityID: String, brightness: UInt8) {
        guard !pendingOff.contains(entityID) else { return }
        guard let session = connection.activeSessionID else {
            _ = fail(entityID, "Régler l’intensité", .disconnected)
            return
        }
        if pendingBrightness[entityID] == nil { store.retainDependency(entityID) }
        pendingBrightness[entityID] = (brightness, session)
        brightnessReady.remove(entityID)
        brightnessTasks[entityID]?.cancel()
        brightnessTasks[entityID] = Task { [weak self, clock, brightnessDebounce] in
            do { try await clock.sleep(for: brightnessDebounce) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.brightnessTasks.removeValue(forKey: entityID)
            self.brightnessReady.insert(entityID)
            self.startReadyBrightness(entityID: entityID)
        }
    }

    /// End-of-gesture flush bypasses the debounce, retaining the last value during an active send.
    func flushBrightness(entityID: String, brightness: UInt8) {
        scheduleBrightness(entityID: entityID, brightness: brightness)
        guard pendingBrightness[entityID] != nil else { return }
        brightnessTasks.removeValue(forKey: entityID)?.cancel()
        brightnessReady.insert(entityID)
        startReadyBrightness(entityID: entityID)
    }

    func cancelScheduledBrightness(entityID: String) {
        brightnessTasks.removeValue(forKey: entityID)?.cancel()
        if pendingBrightness.removeValue(forKey: entityID) != nil { store.releaseDependency(entityID) }
        brightnessReady.remove(entityID)
    }

    private func startReadyBrightness(entityID: String) {
        guard brightnessReady.contains(entityID), !brightnessWorkers.contains(entityID),
              !inFlight.contains(entityID), !pendingOff.contains(entityID) else { return }
        brightnessWorkers.insert(entityID)
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.brightnessWorkers.remove(entityID)
                self.startReadyBrightness(entityID: entityID)
            }
            guard self.brightnessReady.contains(entityID), !self.pendingOff.contains(entityID),
                  let request = self.pendingBrightness.removeValue(forKey: entityID) else { return }
            defer { self.store.releaseDependency(entityID) }
            self.brightnessReady.remove(entityID)
            guard self.connection.activeSessionID == request.session else {
                _ = self.fail(entityID, "Régler l’intensité", .disconnected)
                self.cancelScheduledBrightness(entityID: entityID)
                return
            }
            _ = await self.execute(.lightTurnOn(
                entityID: entityID, parameters: .init(brightness: request.value)
            ))
        }
    }

    private func finishSend(entityID: String) {
        inFlight.remove(entityID)
        let waiters = sendWaiters.removeValue(forKey: entityID) ?? []
        for waiter in waiters { waiter.resume() }
        startReadyBrightness(entityID: entityID)
    }

    /// Read the latest HA state at invocation, rather than a view's captured snapshot.
    func toggleLighting(entityID: String) async -> HACommandStatus {
        guard let entity = store.entity(id: entityID), ["on", "off"].contains(entity.state) else {
            return fail(entityID, "Basculer", .unavailable)
        }
        switch (entity.domain, entity.state) {
        case ("light", "on"): return await execute(.lightTurnOff(entityID: entityID))
        case ("light", "off"): return await execute(.lightTurnOn(entityID: entityID))
        case ("switch", "on"): return await execute(.switchTurnOff(entityID: entityID))
        case ("switch", "off"): return await execute(.switchTurnOn(entityID: entityID))
        default: return fail(entityID, "Basculer", .incompatibleDomain)
        }
    }

    private func prepare(_ command: HACommand, alarmCode: HAAlarmCode?) throws -> (payload: [String: JSONValue], expectedState: String?) {
        if case let .dismissPersistentNotification(notificationID) = command {
            guard !notificationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw HACommandError.invalidParameter
            }
            return ([
                "domain": .string("persistent_notification"), "service": .string("dismiss"),
                "service_data": .object(["notification_id": .string(notificationID)])
            ], nil)
        }
        guard let entity = store.entity(id: command.entityID) else { throw HACommandError.incompatibleDomain }
        guard entity.availability != .unavailable else { throw HACommandError.unavailable }
        let domain: String
        let service: String
        let expected: String?
        var data: [String: JSONValue] = ["entity_id": .string(command.entityID)]
        switch command {
        case let .lightTurnOn(_, parameters):
            guard entity.availability == .available else { throw HACommandError.unavailable }
            guard entity.domain == "light" else { throw HACommandError.incompatibleDomain }
            let capabilities = HALightCapabilities(entity: entity)
            if let brightness = parameters.brightness {
                guard capabilities.supportsBrightness else { throw HACommandError.unsupportedCapability }
                data["brightness"] = .number(Double(brightness))
            }
            if let temperature = parameters.colorTemperatureKelvin {
                guard capabilities.supportsColorTemperature else { throw HACommandError.unsupportedCapability }
                if let min = capabilities.minimumColorTemperature, temperature < min { throw HACommandError.invalidParameter }
                if let max = capabilities.maximumColorTemperature, temperature > max { throw HACommandError.invalidParameter }
                data["color_temp_kelvin"] = .number(Double(temperature))
            }
            if let color = parameters.color {
                guard capabilities.supportsColor else { throw HACommandError.unsupportedCapability }
                data["rgb_color"] = .array([.number(Double(color.red)), .number(Double(color.green)), .number(Double(color.blue))])
            }
            domain = "light"; service = "turn_on"; expected = parameters.brightness == 0 ? "off" : "on"
        case .lightTurnOff:
            guard entity.availability == .available else { throw HACommandError.unavailable }
            guard entity.domain == "light" else { throw HACommandError.incompatibleDomain }
            domain = "light"; service = "turn_off"; expected = "off"
        case .switchTurnOn:
            guard entity.domain == "switch" else { throw HACommandError.incompatibleDomain }
            domain = "switch"; service = "turn_on"; expected = "on"
        case .switchTurnOff:
            guard entity.domain == "switch" else { throw HACommandError.incompatibleDomain }
            domain = "switch"; service = "turn_off"; expected = "off"
        case .fanTurnOn, .fanTurnOff:
            guard entity.domain == "fan" else { throw HACommandError.incompatibleDomain }
            guard entity.availability == .available, store.syncState == .synchronized,
                  ["on", "off"].contains(entity.state) else { throw HACommandError.unavailable }
            let turnsOn = command == .fanTurnOn(entityID: entity.entityID)
            domain = "fan"; service = turnsOn ? "turn_on" : "turn_off"; expected = turnsOn ? "on" : "off"
        case let .mediaPlayerPower(_, on):
            guard entity.domain == "media_player" else { throw HACommandError.incompatibleDomain }
            guard entity.availability == .available, store.syncState == .synchronized else { throw HACommandError.unavailable }
            let snapshot = HAAppleTVSnapshot(entity: entity, selectedEntityID: entity.entityID)
            guard snapshot.powerCommand == command else { throw HACommandError.unsupportedCapability }
            domain = "media_player"; service = on ? "turn_on" : "turn_off"; expected = on ? "on" : "off"
        case let .mediaPlayerTransport(_, action):
            guard entity.domain == "media_player" else { throw HACommandError.incompatibleDomain }
            guard entity.availability == .available, store.syncState == .synchronized else { throw HACommandError.unavailable }
            guard HAAppleTVSnapshot(entity: entity, selectedEntityID: entity.entityID).supports(action) else { throw HACommandError.unsupportedCapability }
            domain = "media_player"; service = action.service
            switch action {
            case .play: expected = "playing"
            case .pause: expected = "paused"
            case let .seek(position): data["seek_position"] = .number(position); expected = nil
            case .previous, .next: expected = nil
            }
        case .inputBooleanTurnOff:
            guard entity.domain == "input_boolean" else { throw HACommandError.incompatibleDomain }
            guard entity.availability == .available, ["on", "off"].contains(entity.state),
                  store.syncState == .synchronized else { throw HACommandError.unavailable }
            domain = "input_boolean"; service = "turn_off"; expected = "off"
        case .coverOpen, .coverClose:
            guard entity.domain == "cover" else { throw HACommandError.incompatibleDomain }
            guard entity.availability == .available, store.syncState == .synchronized else { throw HACommandError.unavailable }
            let opens = command == .coverOpen(entityID: entity.entityID)
            let supported = entity.attributes["supported_features"]?.intValue ?? 0
            guard supported & (opens ? 1 : 2) != 0 else { throw HACommandError.invalidParameter }
            guard entity.state == (opens ? "closed" : "open") else { throw HACommandError.unavailable }
            domain = "cover"; service = opens ? "open_cover" : "close_cover"
            // Service acceptance is not confirmation that physical movement has finished.
            expected = nil
        case .sceneTurnOn:
            guard entity.domain == "scene" else { throw HACommandError.incompatibleDomain }
            domain = "scene"; service = "turn_on"; expected = nil
        case .scriptTurnOn:
            guard entity.domain == "script" else { throw HACommandError.incompatibleDomain }
            domain = "script"; service = "turn_on"; expected = nil
        case let .updateSkip(_, version):
            guard entity.domain == "update" else { throw HACommandError.incompatibleDomain }
            guard store.syncState == .synchronized else { throw HACommandError.unavailable }
            guard entity.skippableUpdateVersion == version else { throw HACommandError.updateNoLongerSkippable }
            domain = "update"; service = "skip"; expected = "off"
        case let .updateInstall(_, backup):
            guard entity.domain == "update" else { throw HACommandError.incompatibleDomain }
            if backup != nil {
                let supported = entity.attributes["supported_features"]?.intValue ?? 0
                guard supported & 8 != 0 else { throw HACommandError.unsupportedCapability }
            }
            if let backup { data["backup"] = .bool(backup) }
            domain = "update"; service = "install"; expected = nil
        case .dismissPersistentNotification:
            preconditionFailure("Commande traitée avant la résolution d’entité")
        case .alarmArmHome, .alarmArmNight, .alarmDisarm:
            guard entity.domain == "alarm_control_panel" else { throw HACommandError.incompatibleDomain }
            guard entity.availability == .available else { throw HACommandError.unavailable }
            let code = alarmCode?.take()
            switch HAAlarmCodeRequirement.resolve(command, entity: entity) {
            case .required:
                guard let code, !code.isEmpty else { throw HACommandError.alarmCodeRequired }
                data["code"] = .string(code)
            case .notRequired: break
            case .undetermined: throw HACommandError.alarmConfiguration
            }
            domain = "alarm_control_panel"
            switch command {
            case .alarmArmHome: service = "alarm_arm_home"; expected = "armed_home"
            case .alarmArmNight: service = "alarm_arm_night"; expected = "armed_night"
            case .alarmDisarm: service = "alarm_disarm"; expected = "disarmed"
            default: preconditionFailure()
            }
        }
        return (["domain": .string(domain), "service": .string(service), "service_data": .object(data)], expected)
    }

    private func awaitConfirmation(
        entityID: String, expectedState: String, baseline: HAEntity?, session: UUID, command: HACommand
    ) async -> Bool {
        let attempts: Int64 = 40
        let interval = confirmationTimeout / attempts
        for _ in 0..<attempts {
            do { try await clock.sleep(for: interval) } catch { return false }
            guard connection.activeSessionID == session, store.syncState == .synchronized else { return false }
            if let current = store.entity(id: entityID), current != baseline,
               Self.matchesExpectedState(current.state, expected: expectedState, command: command) {
                if case let .lightTurnOn(_, parameters) = command, let brightness = parameters.brightness, brightness > 0 {
                    // HA may report rounded brightness; allow one 0–255 step, not any ON update.
                    guard case let .number(actual) = current.attributes["brightness"],
                          actual.isFinite, abs(actual - Double(brightness)) <= 1 else { continue }
                }
                if case let .updateSkip(_, version) = command {
                    guard current.attributes["skipped_version"]?.stringValue == version else { continue }
                }
                return true
            }
        }
        return false
    }

    private func fail(_ id: String, _ action: String, _ error: HACommandError) -> HACommandStatus {
        let status = HACommandStatus.failed(action: action, message: error.localizedDescription)
        statuses[id] = status
        return status
    }

    private func uncertain(_ id: String, _ action: String) -> HACommandStatus {
        let status = HACommandStatus.uncertain(action: action, message: HACommandError.uncertain.localizedDescription)
        statuses[id] = status
        return status
    }

    private static func matchesExpectedState(_ state: String, expected: String, command: HACommand) -> Bool {
        if case let .mediaPlayerPower(_, on) = command {
            return on ? ["on", "idle", "playing", "paused", "buffering"].contains(state) : ["off", "standby"].contains(state)
        }
        return state == expected
    }

    private static func actionDescription(_ command: HACommand) -> String {
        switch command {
        case .lightTurnOn: "Allumer"
        case .lightTurnOff: "Éteindre"
        case .switchTurnOn, .fanTurnOn: "Activer"
        case .switchTurnOff, .fanTurnOff: "Désactiver"
        case let .mediaPlayerPower(id, on):
            id == HAAppleTVSnapshot.entityID
                ? (on ? "Allumer Apple TV" : "Éteindre Apple TV")
                : (on ? "Allumer le lecteur" : "Éteindre le lecteur")
        case let .mediaPlayerTransport(_, action):
            switch action {
            case .play: "Lire"
            case .pause: "Mettre en pause"
            case .previous: "Média précédent"
            case .next: "Média suivant"
            case .seek: "Déplacer la lecture"
            }
        case .inputBooleanTurnOff: "Marquer comme récupéré"
        case .coverOpen: "Ouvrir"
        case .coverClose: "Fermer"
        case .sceneTurnOn: "Déclencher la scène"
        case .scriptTurnOn: "Exécuter le script"
        case .updateInstall: "Installer la mise à jour"
        case .updateSkip: "Ignorer la mise à jour"
        case .dismissPersistentNotification: "Acquitter la notification"
        case .alarmArmHome: "Activer le mode Présence"
        case .alarmArmNight: "Activer le mode Nuit"
        case .alarmDisarm: "Désarmer"
        }
    }

    func isInProgress(entityID: String) -> Bool { inFlight.contains(entityID) }
}

/// Event-driven confirmation, with one timeout and no state polling.
@MainActor
private final class HAInputBooleanOffConfirmation {
    private let store: HAEntityStore
    private let connection: any HAEntityCommanding
    private let entityID: String
    private let session: UUID
    private let clock: any HACommandClock
    private let timeout: Duration
    private var result: Bool?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timer: Task<Void, Never>?

    init(store: HAEntityStore, connection: any HAEntityCommanding, entityID: String,
         session: UUID, clock: any HACommandClock, timeout: Duration) {
        self.store = store; self.connection = connection; self.entityID = entityID
        self.session = session; self.clock = clock; self.timeout = timeout
    }

    func wait() async -> Bool {
        await withTaskCancellationHandler {
            if Task.isCancelled { return false }
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                timer = Task { [weak self, clock, timeout] in
                    do { try await clock.sleep(for: timeout) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.finish(false)
                }
                observe()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(false) }
        }
    }

    private func observe() {
        guard result == nil else { return }
        withObservationTracking {
            _ = store.entity(id: entityID)
            _ = store.syncState
            _ = connection.activeSessionID
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        guard connection.activeSessionID == session, store.syncState == .synchronized,
              let entity = store.entity(id: entityID), entity.availability == .available else { finish(false); return }
        if entity.state == "off" { finish(true) }
    }

    private func finish(_ confirmed: Bool) {
        guard result == nil else { return }
        result = confirmed
        timer?.cancel(); timer = nil
        continuation?.resume(returning: confirmed); continuation = nil
    }
}
